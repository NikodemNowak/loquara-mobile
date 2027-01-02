//! Recognizing while somebody speaks.
//!
//! The recognition runs on its own thread and may fall behind; the audio waits for it in a queue.

use std::cell::Cell;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};

use serde::{Deserialize, Serialize};
use tinyasr::{DEFAULT_CONTEXT_SCORE, Event, Models, Options, Session, Word, lid};

use crate::audio::{Advice, Conditioner};
use crate::recognizer::{Engine, Recognizer, Transcript, join};
use crate::switch::{self, SECOND, Switcher};

/// What a stream made of the samples pushed last.
#[derive(Debug, Default, PartialEq, Serialize)]
pub struct Update {
    /// New pieces of text; the ones before never change.
    pub phrases: Vec<String>,
    /// The text after the last phrase. It may still change; empty when there is none.
    pub tentative: String,
    /// Loudness from 0 to 1.
    pub level: f32,
    pub advice: Option<Advice>,
    /// Seconds of audio that were not recognized yet. Whoever has more ready, from a file, should
    /// wait: all of it is kept in memory.
    pub waiting: f32,
    /// Finished parts of the text, in order.
    pub parts: Vec<Part>,
}

/// A part of a long recording that is done with. The others neither need its audio nor change it, so
/// after a crash the recognition can go on behind the last one with a new stream.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Part {
    /// The same as its phrases, with paragraphs. Joined to the next part with a single space when
    /// `continues` is true, or with an empty line otherwise.
    pub text: String,
    pub language: String,
    /// Samples from the beginning of the stream to the end of the part.
    pub end: usize,
    /// True when the next part continues the same dictation after a language switch.
    #[serde(default)]
    pub continues: bool,
}

/// A recording in progress. Dropping it cancels the recognition.
pub struct Stream {
    conditioner: Conditioner,
    /// None once the audio has ended.
    audio: Option<Sender<Vec<f32>>>,
    heard: Receiver<Heard>,
    tentative: String,
    shared: Arc<Shared>,
    worker: Option<JoinHandle<Result<Transcript, String>>>,
    /// Why the recognition failed.
    failure: Option<String>,
}

/// News from the worker. Phrases come together with what is tentative after them.
struct Heard {
    phrases: Vec<String>,
    tentative: String,
    parts: Vec<Part>,
}

#[derive(Default)]
struct Shared {
    /// Samples in the queue.
    waiting: AtomicUsize,
    is_cancelled: AtomicBool,
}

impl Stream {
    /// Returns at once; the models are loaded in the background. With several `languages` the
    /// spoken one is detected and followed across language changes unless [`Recognizer::save_memory`]
    /// is on. Until the initial language is certain all text is tentative. The likeliest language
    /// should come first, because its text shows up sooner.
    pub fn start(
        recognizer: Arc<Mutex<Recognizer>>,
        languages: &[&str],
        vocabulary: &[&str],
    ) -> Result<Self, String> {
        if languages.is_empty() {
            return Err("no language selected".to_owned());
        }
        let owned = |list: &[&str]| list.iter().map(|&s| s.to_owned()).collect();
        let shared = Arc::new(Shared::default());
        let (audio, queue) = channel();
        let (sender, heard) = channel();
        let worker = Worker {
            recognizer,
            languages: owned(languages),
            vocabulary: owned(vocabulary),
            queue: Queue {
                audio: queue,
                shared: shared.clone(),
                piece: Vec::new().into_iter(),
                taken: 0,
            },
            heard: sender,
            shown: String::new(),
            past_text: String::new(),
            past_continues: false,
        };
        let worker = thread::Builder::new()
            .name("loquara-stream".to_owned())
            .spawn(|| worker.run())
            .map_err(|e| e.to_string())?;
        Ok(Self {
            conditioner: Conditioner::default(),
            audio: Some(audio),
            heard,
            tentative: String::new(),
            shared,
            worker: Some(worker),
            failure: None,
        })
    }

    /// Takes 16 kHz mono samples, any number of them. Does not wait for their recognition.
    pub fn push(&mut self, samples: &[f32]) -> Result<Update, String> {
        let samples = self.conditioner.push(samples);
        if !self.send(samples) {
            self.end()?;
        }
        let (mut phrases, mut parts) = (Vec::new(), Vec::new());
        for heard in self.heard.try_iter() {
            phrases.extend(heard.phrases);
            parts.extend(heard.parts);
            self.tentative = heard.tentative;
        }
        Ok(Update {
            phrases,
            tentative: self.tentative.clone(),
            level: self.conditioner.take_level(),
            advice: self.conditioner.advice(),
            waiting: self.shared.waiting.load(Ordering::Relaxed) as f32 / SECOND as f32,
            parts,
        })
    }

    /// Recognizes what is left and returns the whole text: the phrases, with paragraphs.
    pub fn finish(&mut self) -> Result<Transcript, String> {
        let rest = std::mem::take(&mut self.conditioner).finish();
        self.send(rest);
        self.end()
    }

    /// False when the worker has given up.
    fn send(&self, samples: Vec<f32>) -> bool {
        self.shared
            .waiting
            .fetch_add(samples.len(), Ordering::Relaxed);
        self.audio
            .as_ref()
            .is_some_and(|audio| audio.send(samples).is_ok())
    }

    fn end(&mut self) -> Result<Transcript, String> {
        self.audio = None;
        let result = match self.worker.take() {
            Some(worker) => worker
                .join()
                .unwrap_or_else(|_| Err("internal error while recognizing".to_owned())),
            None => Err("the stream is over".to_owned()),
        };
        if let Err(reason) = &result {
            // The first reason is the one that explains something.
            return Err(self.failure.get_or_insert_with(|| reason.clone()).clone());
        }
        result
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.shared.is_cancelled.store(true, Ordering::Relaxed);
        // The model must be free again when a caller unloads it next.
        self.end().ok();
    }
}

/// The audio to recognize, in pieces of at most a second.
struct Queue {
    audio: Receiver<Vec<f32>>,
    shared: Arc<Shared>,
    /// What is left of the piece taken last.
    piece: std::vec::IntoIter<f32>,
    /// Samples that came out so far.
    taken: usize,
}

impl Queue {
    fn is_cancelled(&self) -> bool {
        self.shared.is_cancelled.load(Ordering::Relaxed)
    }

    /// Seconds of audio that wait.
    fn backlog(&self) -> usize {
        self.shared.waiting.load(Ordering::Relaxed) / SECOND
    }
}

impl Iterator for Queue {
    type Item = Vec<f32>;

    /// Waits for audio. None at its end.
    fn next(&mut self) -> Option<Vec<f32>> {
        while self.piece.len() == 0 {
            self.piece = self.audio.recv().ok()?.into_iter();
        }
        if self.is_cancelled() {
            return None;
        }
        let piece: Vec<f32> = self.piece.by_ref().take(SECOND).collect();
        self.shared
            .waiting
            .fetch_sub(piece.len(), Ordering::Relaxed);
        self.taken += piece.len();
        Some(piece)
    }
}

struct Worker {
    recognizer: Arc<Mutex<Recognizer>>,
    languages: Vec<String>,
    vocabulary: Vec<String>,
    queue: Queue,
    heard: Sender<Heard>,
    /// The tentative text sent last.
    shown: String,
    /// Finished parts before the active session.
    past_text: String,
    /// Whether the last part pushed to `past_text` joins to the next with a single space.
    past_continues: bool,
}

impl Worker {
    fn run(mut self) -> Result<Transcript, String> {
        let mut listener = Listener::default();
        let mut guess = match self.languages.as_slice() {
            [only] => {
                listener.is_sure = true;
                Some(only.clone())
            }
            _ => self.guess(&mut listener)?,
        };
        let live_switch = self.languages.len() > 1 && !self.lock().saves_memory();
        let vocabulary = std::mem::take(&mut self.vocabulary);
        let mut replay_start = self.queue.taken.saturating_sub(listener.audio.len());
        // Keep `listener.audio` until the initial language is confirmed at `ENOUGH` speech.
        let mut replay = if listener.is_sure {
            std::mem::take(&mut listener.audio)
        } else {
            listener.audio.clone()
        };
        let mut last_language = String::new();
        let mut switcher = live_switch.then(|| Switcher::new(&replay));
        let mut held_phrases = Vec::new();
        let mut switched_in = false;

        while let Some(language) = guess {
            last_language.clone_from(&language);
            let engine = self.lock().engine_for(&language)?;
            let mut live = Live::new(&engine.models, &language, &vocabulary)?;
            live.position = replay_start;
            live.origin = replay_start;
            live.committed_end = replay_start;
            live.push(&replay, 0, true)?;
            if let Some(sw) = &mut switcher {
                if std::mem::take(&mut switched_in) {
                    listener.is_sure = true;
                    sw.reset_after_switch(&replay);
                } else {
                    sw.sync_recent(&replay);
                }
            } else if std::mem::take(&mut switched_in) {
                listener.is_sure = true;
            }
            let outcome = self.listen(
                &mut live,
                &engine,
                &language,
                &mut listener,
                switcher.as_mut(),
                &mut held_phrases,
            )?;
            match outcome {
                Listen::End => {
                    let mut parts = std::mem::take(&mut live.parts);
                    let tail = live.finish_tail();
                    for p in &parts {
                        self.push_past(&p.text, p.continues);
                    }
                    if let Some(t) = &tail {
                        self.push_past(&t.text, t.continues);
                        parts.push(t.clone());
                    }
                    if !parts.is_empty() {
                        self.heard
                            .send(Heard {
                                phrases: Vec::new(),
                                tentative: String::new(),
                                parts,
                            })
                            .ok();
                    }
                    return Ok(Transcript::new(self.past_text, language));
                }
                Listen::InitialSwitch(next_lang) => {
                    // Drop any phrases held for the rejected first guess.
                    held_phrases.clear();
                    self.shown.clear();
                    replay_start = self.queue.taken.saturating_sub(listener.audio.len());
                    replay = std::mem::take(&mut listener.audio);
                    switched_in = true;
                    guess = Some(next_lang);
                }
                Listen::Switch {
                    language: next_lang,
                    replay: next_audio,
                    replay_start: next_start,
                    prefix_phrases,
                    parts,
                } => {
                    held_phrases.clear();
                    for p in &parts {
                        self.push_past(&p.text, p.continues);
                    }
                    if !parts.is_empty() || !prefix_phrases.is_empty() {
                        self.heard
                            .send(Heard {
                                phrases: prefix_phrases,
                                tentative: String::new(),
                                parts,
                            })
                            .ok();
                    }
                    self.shown.clear();
                    replay = next_audio;
                    replay_start = next_start;
                    switched_in = true;
                    guess = Some(next_lang);
                }
            }
        }
        Ok(Transcript::new(self.past_text, last_language))
    }

    fn push_past(&mut self, text: &str, continues: bool) {
        if text.is_empty() {
            return;
        }
        if !self.past_text.is_empty() {
            self.past_text
                .push_str(if self.past_continues { " " } else { "\n\n" });
        }
        self.past_text.push_str(text);
        self.past_continues = continues;
    }

    /// Waits for enough speech to try a language. None when nobody said anything.
    fn guess(&mut self, listener: &mut Listener) -> Result<Option<String>, String> {
        // So that it is ready when somebody speaks.
        self.lock().language_id()?;
        while let Some(samples) = self.queue.next() {
            let spoken = listener.hear(&samples, self.lock().language_id()?);
            if listener.is_sure {
                break;
            }
            if spoken < Listener::LIKELY {
                continue;
            }
            let guess = self
                .lock()
                .language_id()?
                .detect(&listener.audio, &self.candidates());
            if let Some((language, _)) = guess
                && (spoken >= Listener::ANY || self.languages.first() == Some(&language))
            {
                return Ok(Some(language));
            }
        }
        listener.is_sure = true;
        self.check_cancelled()?;
        self.lock().detect(&listener.audio, &self.candidates())
    }

    /// Recognizes until the audio ends, or returns a language switch.
    fn listen(
        &mut self,
        live: &mut Live,
        engine: &Arc<Engine>,
        language: &str,
        listener: &mut Listener,
        mut switcher: Option<&mut Switcher>,
        held_phrases: &mut Vec<String>,
    ) -> Result<Listen, String> {
        loop {
            let pending = switcher.as_ref().is_some_and(|s| s.turn_pending);
            let hold = !listener.is_sure || pending;
            self.show(live, !hold, held_phrases);
            let samples = self.queue.next();
            self.check_cancelled()?;
            if let Some(samples) = &samples {
                // Delay 5-minute division briefly while a pending turn switch is being decided.
                live.push(samples, self.queue.backlog(), !pending)?;
                if let Some(sw) = switcher.as_deref_mut() {
                    sw.push(samples);
                }
            }
            if !listener.is_sure {
                match &samples {
                    Some(samples) => {
                        listener.hear(samples, self.lock().language_id()?);
                    }
                    None => listener.is_sure = true,
                }
                if listener.is_sure {
                    let spoken = self.lock().detect(&listener.audio, &self.candidates())?;
                    if let Some(spoken) = spoken
                        && spoken != language
                    {
                        return Ok(Listen::InitialSwitch(spoken));
                    }
                    let tail_start = listener.audio.len().saturating_sub(Switcher::SLIDE_WINDOW);
                    let keep_tail = listener
                        .audio
                        .get(tail_start..)
                        .unwrap_or_default()
                        .to_vec();
                    listener.audio = Vec::new();
                    if let Some(sw) = switcher.as_deref_mut() {
                        sw.reset_after_switch(&keep_tail);
                        // Wait only 1 s after the initial lock before rolling checks start.
                        sw.since_switch = Switcher::SLIDE_WINDOW.saturating_sub(SECOND);
                    }
                    self.show(live, true, held_phrases);
                }
            } else if let Some(sw) = switcher.as_deref_mut() {
                let is_eof = samples.is_none();
                if !sw.turn_pending && !live.phrases.is_empty() {
                    // Show finished sentences right away, then inspect the next turn from the end
                    // of the last committed word so speech spoken before the commit is not lost.
                    self.show(live, true, held_phrases);
                    sw.begin_turn(
                        live.position,
                        live.committed_end,
                        live.words.len(),
                        live.session_gen,
                    );
                    if is_eof {
                        return Ok(Listen::End);
                    }
                    continue;
                }
                let saw_commit = !live.phrases.is_empty();
                if let Some(next) =
                    self.maybe_switch(live, engine, language, sw, saw_commit, is_eof)?
                {
                    return Ok(next);
                }
            }
            if samples.is_none() {
                if switcher.as_ref().is_some_and(|s| s.turn_pending) {
                    self.show(live, true, held_phrases);
                }
                return Ok(Listen::End);
            }
        }
    }

    /// Checks for a language change after a sentence ends, or on a rolling pause-free window.
    fn maybe_switch(
        &mut self,
        live: &mut Live,
        engine: &Arc<Engine>,
        language: &str,
        sw: &mut Switcher,
        saw_commit: bool,
        is_eof: bool,
    ) -> Result<Option<Listen>, String> {
        let mut turn_ended = is_eof;
        if sw.turn_pending && saw_commit && !sw.turn_audio.is_empty() {
            turn_ended = true;
        }
        // Check the start of a new turn right after a committed sentence.
        if sw.turn_pending {
            let need_check =
                sw.turn_unchecked >= SECOND / 2 || (turn_ended && !sw.turn_audio.is_empty());
            if need_check {
                sw.turn_unchecked = 0;
                // Skip Silero VAD until cheap frame energy suggests enough speech is present.
                let min_loud = if turn_ended {
                    Switcher::TURN_SHORT
                } else {
                    Switcher::TURN_CHECK
                };
                if switch::loud_samples(&sw.turn_audio) < min_loud {
                    if turn_ended || sw.turn_audio.len() >= Listener::LONGEST {
                        sw.turn_pending = false;
                        sw.turn_audio.clear();
                    }
                    return Ok(None);
                }
                let (speech, spoken) = {
                    let mut guard = self.lock();
                    let lid_m = guard.language_id()?;
                    let ranges = lid_m.speech_ranges(&sw.turn_audio).unwrap_or_default();
                    let spoken: usize = ranges.iter().map(|(a, b)| b.saturating_sub(*a)).sum();
                    let speech = switch::collect_ranges(&sw.turn_audio, &ranges);
                    if let Some(&(first, _)) = ranges.first() {
                        let trim =
                            first.saturating_sub(SECOND) / Listener::FRAMES * Listener::FRAMES;
                        if trim > 0 && trim <= sw.turn_audio.len() {
                            sw.turn_audio.drain(..trim);
                            sw.turn_start += trim;
                        }
                    }
                    (speech, spoken)
                };
                if turn_ended && spoken < Switcher::TURN_SHORT {
                    sw.turn_pending = false;
                    sw.turn_audio.clear();
                    return Ok(None);
                }
                if spoken >= Switcher::TURN_CHECK || (turn_ended && spoken >= Switcher::TURN_SHORT)
                {
                    let clip = speech
                        .get(..speech.len().min(Switcher::TURN_MAX))
                        .unwrap_or(&speech);
                    let probs = self.lid_probs(clip)?;
                    if let Some((best_l, best_p)) = probs.first().cloned() {
                        if best_l == language {
                            sw.turn_pending = false;
                            sw.turn_audio.clear();
                            sw.streak = None;
                            return Ok(None);
                        }
                        if spoken >= Switcher::TURN_SURE || best_p >= 0.85 || turn_ended {
                            let cur_p = probs
                                .iter()
                                .find(|(l, _)| l == language)
                                .map_or(0.001, |(_, p)| *p);
                            let accept = best_p >= 0.45
                                && self.verify_with_fit(
                                    clip,
                                    engine,
                                    language,
                                    &best_l,
                                    cur_p,
                                    best_p,
                                    Switcher::ASR_MARGIN_TURN,
                                    Switcher::FIT_HYS_TURN,
                                );
                            if accept {
                                let mut parts = std::mem::take(&mut live.parts);
                                if let Some(part) =
                                    live.end_turn(sw.turn_word_mark, sw.turn_gen, sw.turn_start)
                                {
                                    parts.push(part);
                                }
                                let replay = std::mem::take(&mut sw.turn_audio);
                                let replay_start = sw.turn_start;
                                return Ok(Some(Listen::Switch {
                                    language: best_l,
                                    replay,
                                    replay_start,
                                    prefix_phrases: Vec::new(),
                                    parts,
                                }));
                            }
                            sw.turn_pending = false;
                            sw.turn_audio.clear();
                            sw.cooldown = Switcher::REJECT_COOLDOWN;
                            return Ok(None);
                        }
                    }
                } else if sw.turn_audio.len() >= Listener::LONGEST {
                    sw.turn_pending = false;
                    sw.turn_audio.clear();
                }
            }
            return Ok(None);
        }

        // Rolling check for switches without a pause.
        if sw.cooldown > 0
            || sw.since_switch < Switcher::SLIDE_WINDOW
            || sw.slide_unchecked < sw.slide_step()
            || sw.recent.len() < Switcher::SLIDE_WINDOW
        {
            return Ok(None);
        }
        sw.slide_unchecked = 0;
        let win_start = sw.recent.len() - Switcher::SLIDE_WINDOW;
        let win = sw.recent.get(win_start..).unwrap_or_default();
        if switch::is_quiet(win) {
            sw.streak = None;
            sw.reset_confident();
            return Ok(None);
        }
        let (speech, spoken) = {
            let mut guard = self.lock();
            let lid_m = guard.language_id()?;
            let ranges = lid_m.speech_ranges(win).unwrap_or_default();
            let spoken: usize = ranges.iter().map(|(a, b)| b.saturating_sub(*a)).sum();
            (switch::collect_ranges(win, &ranges), spoken)
        };
        if spoken < Switcher::SLIDE_MIN_SPEECH {
            sw.streak = None;
            sw.reset_confident();
            return Ok(None);
        }
        let probs = self.lid_probs(&speech)?;
        let Some((best_l, best_p)) = probs.first().cloned() else {
            return Ok(None);
        };
        if best_l == language {
            sw.streak = None;
            sw.note_confident(best_p);
            return Ok(None);
        }
        sw.reset_confident();
        if best_p < 0.85 {
            sw.streak = None;
            return Ok(None);
        }
        let hits = match &sw.streak {
            Some((prev, n)) if prev == &best_l => n + 1,
            _ => 1,
        };
        sw.streak = Some((best_l.clone(), hits));
        if best_p < 0.90 && hits < 2 {
            return Ok(None);
        }
        let cur_p = probs
            .iter()
            .find(|(l, _)| l == language)
            .map_or(0.001, |(_, p)| *p);
        if !self.verify_with_fit(
            &speech,
            engine,
            language,
            &best_l,
            cur_p,
            best_p,
            Switcher::ASR_MARGIN_SLIDE,
            Switcher::FIT_HYS_SLIDE,
        ) {
            sw.streak = None;
            sw.cooldown = Switcher::REJECT_COOLDOWN;
            return Ok(None);
        }
        // Step back in 1 s chunks to find roughly where the new language began.
        let recent_len = sw.recent.len();
        let recent_origin = live.position.saturating_sub(recent_len);
        let mut back = Switcher::SLIDE_WINDOW;
        while back + Switcher::BACKTRACK_STEP <= recent_len {
            let end = recent_len - back;
            let start = end - Switcher::BACKTRACK_STEP;
            let chunk = sw.recent.get(start..end).unwrap_or_default();
            if switch::is_quiet(chunk) {
                break;
            }
            let chunk_speech = {
                let mut guard = self.lock();
                guard.language_id()?.speech(chunk).unwrap_or_default()
            };
            if chunk_speech.len() < Switcher::BACKTRACK_MIN_SPEECH {
                break;
            }
            let bp = self.lid_probs(&chunk_speech)?;
            if bp.first().is_some_and(|(l, _)| l == &best_l) {
                back += Switcher::BACKTRACK_STEP;
            } else {
                break;
            }
        }
        let approx = live.position.saturating_sub(back).max(live.committed_end);
        let cut = switch::quiet_cut(
            &sw.recent,
            recent_origin,
            approx,
            live.committed_end,
            &live.last_open_words,
            live.origin,
        );
        let mut parts = std::mem::take(&mut live.parts);
        let (prefix_phrases, part) = live.end_session_at(cut);
        if let Some(p) = part {
            parts.push(p);
        }
        let keep_from = cut.saturating_sub(recent_origin).min(sw.recent.len());
        let replay = sw.recent.get(keep_from..).unwrap_or_default().to_vec();
        Ok(Some(Listen::Switch {
            language: best_l,
            replay,
            replay_start: cut,
            prefix_phrases,
            parts,
        }))
    }

    fn lid_probs(&mut self, speech: &[f32]) -> Result<Vec<(String, f32)>, String> {
        if speech.is_empty() {
            return Ok(Vec::new());
        }
        let mut guard = self.lock();
        let lid_m = guard.language_id()?;
        let probs = lid_m.predict_parallel(speech, lid::Mode::Fast);
        let cands = self.candidates();
        let restricted = lid_m.restrict(&probs, &cands);
        let mut out: Vec<(String, f32)> = cands
            .iter()
            .filter_map(|&c| {
                let idx = lid_m
                    .languages()
                    .iter()
                    .position(|l| l.eq_ignore_ascii_case(c))?;
                let p = *restricted.get(idx)?;
                Some((c.to_owned(), p))
            })
            .collect();
        // Renormalize over the chosen languages so "other" mass does not block confident switches.
        let sum: f32 = out.iter().map(|(_, p)| *p).sum();
        if sum > 0.0 {
            for (_, p) in &mut out {
                *p /= sum;
            }
        }
        out.sort_by(|a, b| b.1.total_cmp(&a.1));
        Ok(out)
    }

    /// Scores the active and candidate recognizers on the same audio using
    /// [`asr_score`] `+ 2.0 * ln(lid_p + 0.001)`, also requiring the candidate's own
    /// [`asr_score`] to clear `asr_margin`. On rejection or candidate load error,
    /// keeps the active pack loaded and stays with the current language.
    #[allow(clippy::too_many_arguments)]
    fn verify_with_fit(
        &mut self,
        speech: &[f32],
        cur_engine: &Arc<Engine>,
        cur_lang: &str,
        cand_lang: &str,
        cur_p: f32,
        cand_p: f32,
        asr_margin: f32,
        hysteresis: f32,
    ) -> bool {
        let mut padded = Vec::with_capacity(speech.len() + 9_600);
        padded.resize(3_200, 0.0);
        padded.extend_from_slice(speech);
        padded.resize(padded.len() + 6_400, 0.0);

        let Ok(cur_fit) = cur_engine
            .models
            .fit_score(&padded, cur_lang, tinyasr::DEFAULT_BEAM)
        else {
            return false;
        };
        let cand_engine = self.lock().engine_for(cand_lang);
        let (cand_fit, cand_pnc) = match cand_engine {
            Ok(eng) => match eng
                .models
                .fit_score(&padded, cand_lang, tinyasr::DEFAULT_BEAM)
            {
                Ok(fit) => (fit, eng.models.has_pnc()),
                Err(_) => {
                    self.lock().restore_engine(cur_engine.clone());
                    return false;
                }
            },
            Err(_) => {
                self.lock().restore_engine(cur_engine.clone());
                return false;
            }
        };
        let by_chars = alphabetic(cur_lang) && alphabetic(cand_lang);
        let cur_asr = asr_score(cur_fit, by_chars, cur_engine.models.has_pnc());
        let cand_asr = asr_score(cand_fit, by_chars, cand_pnc);
        let cur_score = cur_asr + 2.0 * (cur_p + 0.001).ln();
        let cand_score = cand_asr + 2.0 * (cand_p + 0.001).ln();
        let win = cand_asr > cur_asr + asr_margin && cand_score > cur_score + hysteresis;
        if !win {
            self.lock().restore_engine(cur_engine.clone());
        }
        win
    }

    /// Everything is tentative until the language is sure.
    fn show(&mut self, live: &mut Live, is_sure: bool, held_phrases: &mut Vec<String>) {
        let mut parts = Vec::new();
        let (phrases, tentative) = if is_sure {
            let mut flushed = std::mem::take(held_phrases);
            flushed.append(&mut live.phrases);
            parts = std::mem::take(&mut live.parts);
            for p in &parts {
                self.push_past(&p.text, p.continues);
            }
            (flushed, live.tentative.clone())
        } else {
            held_phrases.append(&mut live.phrases);
            let all = held_phrases
                .iter()
                .chain([&live.tentative])
                .map(String::as_str)
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>();
            (Vec::new(), all.join(" "))
        };
        if phrases.is_empty() && parts.is_empty() && tentative == self.shown {
            return;
        }
        self.shown.clone_from(&tentative);
        // Nobody listens any more when the stream was cancelled.
        self.heard
            .send(Heard {
                phrases,
                tentative,
                parts,
            })
            .ok();
    }

    fn candidates(&self) -> Vec<&str> {
        self.languages.iter().map(String::as_str).collect()
    }

    fn check_cancelled(&self) -> Result<(), String> {
        if self.queue.is_cancelled() {
            return Err("cancelled".to_owned());
        }
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Recognizer> {
        self.recognizer
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

enum Listen {
    End,
    InitialSwitch(String),
    Switch {
        language: String,
        replay: Vec<f32>,
        replay_start: usize,
        prefix_phrases: Vec<String>,
        parts: Vec<Part>,
    },
}

/// Collects audio until there is enough speech to tell its language.
#[derive(Default)]
struct Listener {
    audio: Vec<f32>,
    unchecked: usize,
    is_sure: bool,
}

impl Listener {
    /// After that much speech the first language is tried, if it sounds like it ...
    const LIKELY: usize = SECOND * 5 / 4;
    /// ... and after that much any.
    const ANY: usize = 2 * SECOND;
    /// More speech does not make the detection better.
    const ENOUGH: usize = 4 * SECOND;
    /// Somebody who said only a word or two wants to see it.
    const LONGEST: usize = 12 * SECOND;

    /// Samples after which frames of both 640 and 512 samples begin.
    const FRAMES: usize = 2560;

    /// Returns how much speech there was so far, or 0 when it is too early to look again.
    fn hear(&mut self, samples: &[f32], model: &lid::Model) -> usize {
        self.audio.extend_from_slice(samples);
        self.unchecked += samples.len();
        if self.unchecked < SECOND / 4 {
            return 0;
        }
        self.unchecked = 0;
        let speech = model.speech_ranges(&self.audio).unwrap_or_default();
        let spoken = speech.iter().map(|(from, to)| to - from).sum();
        // Without the silence before the first word, however long it was.
        let start = speech.first().map_or(self.audio.len(), |(start, _)| *start);
        // Cut where the frames of the recognizer and its voice detection begin, or it hears another
        // text now and then.
        let start = start.saturating_sub(SECOND) / Self::FRAMES * Self::FRAMES;
        self.audio.drain(..start);
        self.is_sure = spoken >= Self::ENOUGH || self.audio.len() >= Self::LONGEST;
        spoken
    }
}

/// Text of a recording that goes on.
struct Live<'a> {
    models: &'a Models,
    language: &'a str,
    vocabulary: Vec<&'a str>,
    /// Final text that was not shown yet.
    phrases: Vec<String>,
    /// What follows it so far.
    tentative: String,
    session: Session<'a>,
    /// See [`Self::PACE`].
    pace: Rc<Cell<f64>>,
    /// What the session is certain of.
    words: Vec<Word>,
    /// Text of the sessions before.
    text: String,
    /// The same, as far as it was not shown yet.
    parts: Vec<Part>,
    /// Samples of the stream heard so far, ...
    position: usize,
    /// Stream sample where this session started (word times are relative to it).
    origin: usize,
    /// Stream sample at the end of the last committed word in this session.
    committed_end: usize,
    /// Bumped whenever `restart` or `divide` begins a new underlying session.
    session_gen: u64,
    /// ... and by this session.
    length: usize,
    /// The last sentence is over and the next one has not begun.
    is_between: bool,
    /// Latest uncommitted full-context words (times relative to `origin`).
    last_open_words: Vec<Word>,
    /// The end of the audio.
    recent: Vec<f32>,
    /// Samples since the session last had something to say.
    idle: usize,
}

impl<'a> Live<'a> {
    /// A session recognizes the sentence in progress over and over, waiting in between 1.5 times as
    /// long as its clock says it took (seconds), or 0.3 s.
    const PACE: f64 = 0.6;
    /// The first words of a sentence come as soon as possible. Until then a session also uses its
    /// fast pass, which it gives up at the pace above to save work.
    const PACE_FIRST: f64 = 0.02;
    /// With that much audio waiting (seconds) it catches up.
    const BEHIND: usize = 3;
    const PACE_BEHIND: f64 = 6.0;
    /// After that much silence a new session starts, because one keeps the audio of a pause. Speech
    /// that this session might have missed is in the last seconds, which the new one hears too.
    const PAUSE: usize = 30 * SECOND;
    const OVERLAP: usize = 6 * SECOND;
    /// A session keeps all its words to divide them into paragraphs at its end. So after that long the
    /// next pause between two sentences ends it, and the work and memory it takes stay the same for
    /// hours.
    const LONG: usize = 5 * 60 * SECOND;
    /// What a session looks at in one step.
    const FRAME: usize = 640;

    fn new(
        models: &'a Models,
        language: &'a str,
        vocabulary: &'a [String],
    ) -> Result<Self, String> {
        let pace = Rc::new(Cell::new(Self::PACE));
        let vocabulary: Vec<&str> = vocabulary.iter().map(String::as_str).collect();
        Ok(Self {
            session: session(models, language, &vocabulary, &pace)?,
            models,
            language,
            vocabulary,
            phrases: Vec::new(),
            tentative: String::new(),
            pace,
            words: Vec::new(),
            text: String::new(),
            parts: Vec::new(),
            position: 0,
            origin: 0,
            committed_end: 0,
            session_gen: 0,
            length: 0,
            is_between: false,
            last_open_words: Vec::new(),
            recent: Vec::new(),
            idle: 0,
        })
    }

    fn push(&mut self, samples: &[f32], backlog: usize, may_divide: bool) -> Result<(), String> {
        self.pace.set(if backlog >= Self::BEHIND {
            Self::PACE_BEHIND
        } else if self.tentative.is_empty() {
            Self::PACE_FIRST
        } else {
            Self::PACE
        });
        // Only in small steps can the pause be found before somebody speaks again.
        let step = if self.length + samples.len() < Self::LONG {
            samples.len().max(1)
        } else {
            Self::FRAME
        };
        for samples in samples.chunks(step) {
            self.idle += samples.len();
            self.length += samples.len();
            self.position += samples.len();
            let events = self.session.push(samples);
            self.take(events);
            self.recent.extend_from_slice(samples);
            let old = self.recent.len().saturating_sub(Self::OVERLAP);
            self.recent.drain(..old);
            if self.idle >= Self::PAUSE {
                self.restart()?;
            } else if may_divide
                && self.length >= Self::LONG
                && self.is_between
                && let Some(next) = self.next_sentence()
            {
                self.divide(next)?;
            }
        }
        Ok(())
    }

    /// During a long pause. The session may have missed the beginning of speech.
    fn restart(&mut self) -> Result<(), String> {
        let next = session(self.models, self.language, &self.vocabulary, &self.pace)?;
        let events = std::mem::replace(&mut self.session, next).finish();
        let hears_again = !events
            .iter()
            .any(|e| matches!(e, Event::Commit(w) if !w.is_empty()));
        self.take(events);
        let again = if hears_again { self.recent.len() } else { 0 };
        self.end_session(self.position - again);
        self.origin = self.position - again;
        self.committed_end = self.origin;
        self.last_open_words.clear();
        self.session_gen += 1;
        self.idle = 0;
        self.length = again;
        self.is_between = false;
        if hears_again {
            let events = self.session.push(&self.recent);
            self.take(events);
        }
        Ok(())
    }

    /// How many of the last samples belong after the last sentence. The next one may have begun
    /// before the session tells, so this looks for the quietest moment since. None when the pause
    /// is too short or long gone.
    fn next_sentence(&self) -> Option<usize> {
        let end = self.words.last()?.end * SECOND as f32;
        let frames: Vec<&[f32]> = self
            .recent
            .rchunks_exact(Self::FRAME)
            .zip(1..)
            .take_while(|(_, frame)| (self.length - frame * Self::FRAME) as f32 >= end)
            .map(|(samples, _)| samples)
            .collect();
        let (quietest, _) = frames
            .windows(4)
            .map(|frames| {
                frames
                    .iter()
                    .copied()
                    .flatten()
                    .map(|sample| sample * sample)
                    .sum()
            })
            .enumerate()
            .min_by(|(_, a): &(usize, f32), (_, b)| a.total_cmp(b))?;
        Some((quietest + 2) * Self::FRAME)
    }

    /// Ends the session after the last sentence. The next one hears what came after it.
    fn divide(&mut self, next: usize) -> Result<(), String> {
        let end = (self.length - next) as f32 / SECOND as f32;
        let fresh = session(self.models, self.language, &self.vocabulary, &self.pace)?;
        for event in std::mem::replace(&mut self.session, fresh).finish() {
            // With paragraphs, and without what it made of the beginning of the next sentence.
            if let Event::Replace(mut words) = event {
                words.retain(|word| word.start < end);
                self.words = words;
            }
        }
        self.end_session(self.position - next);
        self.origin = self.position - next;
        self.committed_end = self.origin;
        self.last_open_words.clear();
        self.session_gen += 1;
        self.idle = 0;
        self.length = next;
        self.is_between = false;
        let again = self.recent.split_off(self.recent.len() - next);
        let events = self.session.push(&again);
        self.take(events);
        self.recent = again;
        Ok(())
    }

    fn take(&mut self, events: Vec<Event>) {
        for event in events {
            match event {
                Event::Commit(words) => {
                    let phrase = join(&words);
                    if !phrase.is_empty() {
                        self.idle = 0;
                        self.phrases.push(phrase);
                    }
                    if let Some(last) = words.last() {
                        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                        let end_pos = self.origin
                            + (last.end.clamp(0.0, 1e9) * SECOND as f32).round() as usize;
                        self.committed_end = self.committed_end.max(end_pos.min(self.position));
                    }
                    self.tentative.clear();
                    self.last_open_words.clear();
                    self.is_between = true;
                    self.words.extend(words);
                }
                // The same words with paragraphs, at the end.
                Event::Replace(words) => self.words = words,
                Event::Partial { open, tail } => {
                    self.tentative = join(&[open.clone(), tail].concat());
                    self.last_open_words = open;
                    if !self.tentative.is_empty() {
                        self.is_between = false;
                        self.idle = 0;
                    }
                }
                Event::Eou { .. } => {}
            }
        }
    }

    /// `end` is where the next one begins.
    fn end_session(&mut self, end: usize) {
        if let Some(part) = self.take_part(end, false) {
            if !self.text.is_empty() {
                // Whoever is silent or speaks for so long starts something new.
                self.text.push_str("\n\n");
            }
            self.text.push_str(&part.text);
            self.parts.push(part);
        }
    }

    fn take_part(&mut self, end: usize, continues: bool) -> Option<Part> {
        let text = join(&std::mem::take(&mut self.words));
        if text.is_empty() {
            return None;
        }
        Some(Part {
            text,
            language: self.language.to_owned(),
            end,
            continues,
        })
    }

    /// Ends the session at a turn switch, dropping any words committed while the new turn was
    /// pending so the replayed audio is never emitted twice in two languages.
    fn end_turn(&mut self, word_mark: usize, mark_gen: u64, turn_start: usize) -> Option<Part> {
        if self.session_gen == mark_gen {
            self.words.truncate(word_mark.min(self.words.len()));
        } else {
            let cut_sec = turn_start.saturating_sub(self.origin) as f32 / SECOND as f32;
            self.words.retain(|w| w.start < cut_sec);
        }
        self.phrases.clear();
        self.last_open_words.clear();
        self.take_part(turn_start, true)
    }

    /// Ends the session at `cut`, keeping open words that ended before the cut.
    fn end_session_at(&mut self, cut: usize) -> (Vec<String>, Option<Part>) {
        let cut_sec = cut.saturating_sub(self.origin) as f32 / SECOND as f32;
        let prefix: Vec<Word> = self
            .last_open_words
            .drain(..)
            .filter(|w| w.end <= cut_sec + 0.02)
            .collect();
        let mut prefix_phrases = std::mem::take(&mut self.phrases);
        if !prefix.is_empty() {
            let p = join(&prefix);
            if !p.is_empty() {
                prefix_phrases.push(p);
            }
            self.words.extend(prefix);
        }
        (prefix_phrases, self.take_part(cut, true))
    }

    fn finish_tail(mut self) -> Option<Part> {
        let events = self.session.finish();
        self.take(events);
        self.take_part(self.position, false)
    }
}

/// Whether a language is written with letters: Chinese, Japanese, Korean, Thai, Lao, Burmese and Khmer are not
/// measured by [`asr_score`]'s characters.
fn alphabetic(code: &str) -> bool {
    let base = code.split(['-', '_']).next().unwrap_or(code);
    !matches!(base, "ja" | "zh" | "yue" | "ko" | "th" | "lo" | "my" | "km")
}

/// How well a model explains some speech: its log-probability and a bonus for what it wrote, which a model hearing
/// another language writes little of. The bonus is per letter: vocabularies differ in how many tokens a word takes
/// (the English model takes 30% fewer). Where letters do not compare, it is per token, and the tokens of the English
/// model (the one with punctuation) count for more.
fn asr_score(fit: tinyasr::Fit, by_chars: bool, long_tokens: bool) -> f32 {
    if !fit.logp.is_finite() {
        return f32::NEG_INFINITY;
    }
    let bonus = match (by_chars, long_tokens) {
        (true, _) => 0.35 * fit.chars as f32,
        (false, true) => fit.tokens as f32,
        (false, false) => 0.7 * fit.tokens as f32,
    };
    fit.logp + bonus
}

fn session<'m>(
    models: &'m Models,
    language: &str,
    vocabulary: &[&str],
    pace: &Rc<Cell<f64>>,
) -> Result<Session<'m>, String> {
    let (time, pace) = (Cell::new(0.0), pace.clone());
    let options = Options {
        // Not the real time, so that the same audio always gives the same text.
        clock: Some(Box::new(move || time.replace(time.get() + pace.get()))),
        ..Options::default()
    };
    let mut session = Session::new(models, language, options)?;
    session.set_context_phrases(vocabulary, DEFAULT_CONTEXT_SCORE);
    Ok(session)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn part_continues_defaults_false_and_serializes() {
        let legacy: Part =
            serde_json::from_str(r#"{"text":"Hello.","language":"en","end":16000}"#).unwrap();
        assert!(!legacy.continues);
        let switched = Part {
            text: "Hello.".to_owned(),
            language: "en".to_owned(),
            end: 16_000,
            continues: true,
        };
        let json = serde_json::to_string(&switched).unwrap();
        assert!(json.contains("\"continues\":true"), "{json}");
        let roundtrip: Part = serde_json::from_str(&json).unwrap();
        assert_eq!(roundtrip, switched);
    }

    #[test]
    fn push_past_uses_space_only_when_previous_part_continues() {
        let (_, queue) = channel();
        let (heard, _) = channel();
        let mut worker = Worker {
            recognizer: Arc::new(Mutex::new(Recognizer::new(std::path::PathBuf::new(), 1))),
            languages: vec!["pl".to_owned(), "en".to_owned()],
            vocabulary: Vec::new(),
            queue: Queue {
                audio: queue,
                shared: Arc::new(Shared::default()),
                piece: Vec::new().into_iter(),
                taken: 0,
            },
            heard,
            shown: String::new(),
            past_text: String::new(),
            past_continues: false,
        };
        worker.push_past("Cześć.", true);
        worker.push_past("", false);
        worker.push_past("Hello.", false);
        worker.push_past("Later.", true);
        worker.push_past("Again.", false);
        assert_eq!(worker.past_text, "Cześć. Hello.\n\nLater. Again.");
        assert!(!worker.past_continues);
    }
}
