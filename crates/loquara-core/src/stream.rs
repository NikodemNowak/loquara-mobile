//! Recognizing while somebody speaks.
//!
//! The recognition runs on its own thread and may fall behind; the audio waits for it in a queue.

use std::cell::Cell;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};

use serde::Serialize;
use tinyasr::{DEFAULT_CONTEXT_SCORE, Event, Models, Options, Session, Word, lid};

use crate::audio::{Advice, Conditioner};
use crate::recognizer::{Recognizer, Transcript, join};

const SECOND: usize = 16_000;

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
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Part {
    /// The same as its phrases, with paragraphs. The whole text is all parts with empty lines
    /// between them.
    pub text: String,
    pub language: String,
    /// Samples from the beginning of the stream to the end of the part.
    pub end: usize,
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
    /// spoken one is detected. Until that is certain all text is tentative. The likeliest language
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
        let vocabulary = std::mem::take(&mut self.vocabulary);
        while let Some(language) = guess {
            // Loaded models can be used without holding up others.
            let engine = self.lock().engine_for(&language)?;
            let mut live = Live::new(&engine.models, &language, &vocabulary)?;
            live.position = self.queue.taken - listener.audio.len();
            live.push(&listener.audio, 0)?;
            guess = self.listen(&mut live, &language, &mut listener)?;
            if guess.is_none() {
                return Ok(Transcript::new(live.finish(), language));
            }
        }
        Ok(Transcript::default())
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

    /// Recognizes until the audio ends, or returns the language if it turns out to be another.
    fn listen(
        &mut self,
        live: &mut Live,
        language: &str,
        listener: &mut Listener,
    ) -> Result<Option<String>, String> {
        loop {
            self.show(live, listener.is_sure);
            let samples = self.queue.next();
            self.check_cancelled()?;
            if let Some(samples) = &samples {
                live.push(samples, self.queue.backlog())?;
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
                    if spoken.as_deref().is_some_and(|spoken| spoken != language) {
                        return Ok(spoken);
                    }
                    listener.audio = Vec::new();
                }
            }
            if samples.is_none() {
                return Ok(None);
            }
        }
    }

    /// Everything is tentative until the language is sure.
    fn show(&mut self, live: &mut Live, is_sure: bool) {
        let mut parts = Vec::new();
        let (phrases, tentative) = if is_sure {
            parts = std::mem::take(&mut live.parts);
            (std::mem::take(&mut live.phrases), live.tentative.clone())
        } else {
            let all = live.phrases.iter().chain([&live.tentative]);
            let all: Vec<&str> = all.map(String::as_str).filter(|s| !s.is_empty()).collect();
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
    /// ... and by this session.
    length: usize,
    /// The last sentence is over and the next one has not begun.
    is_between: bool,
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
            length: 0,
            is_between: false,
            recent: Vec::new(),
            idle: 0,
        })
    }

    fn push(&mut self, samples: &[f32], backlog: usize) -> Result<(), String> {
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
            } else if self.length >= Self::LONG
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
                    self.tentative.clear();
                    self.is_between = true;
                    self.words.extend(words);
                }
                // The same words with paragraphs, at the end.
                Event::Replace(words) => self.words = words,
                Event::Partial { open, tail } => {
                    self.tentative = join(&[open, tail].concat());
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
        let text = join(&std::mem::take(&mut self.words));
        if text.is_empty() {
            return;
        }
        if !self.text.is_empty() {
            // Whoever is silent or speaks for so long starts something new.
            self.text.push_str("\n\n");
        }
        self.text.push_str(&text);
        self.parts.push(Part {
            text,
            language: self.language.to_owned(),
            end,
        });
    }

    fn finish(mut self) -> String {
        let events = self.session.finish();
        self.take(events);
        self.end_session(self.position);
        self.text
    }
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
