//! Turning a recording into text with whichever installed pack fits its language.

use std::path::PathBuf;
use std::sync::Arc;

use serde::Serialize;
use tinyasr::{DEFAULT_BEAM, DEFAULT_CONTEXT_SCORE, Models, Transcription, Word, lid};

use crate::audio;
use crate::catalogue::{ModelPack, languages, packs_for};
#[cfg(target_vendor = "apple")]
use crate::mapped;
use crate::store;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Transcript {
    pub text: String,
    /// Code of the recognized language; empty when nothing was said.
    pub language: String,
}

impl Transcript {
    pub(crate) fn new(text: String, language: String) -> Self {
        if text.is_empty() {
            return Self::default();
        }
        Self { text, language }
    }
}

/// Less speech than this does not tell a language that nobody chose.
const FOREIGN_SPEECH: usize = 3 * 16_000;
/// How sure its detection has to be: a question about a language that nobody spoke is worse than none.
const FOREIGN_SURE: f32 = 0.85;

pub(crate) struct Engine {
    pack: &'static ModelPack,
    pub(crate) models: Models,
}

/// Keeps at most one language pack in memory and swaps it when the language changes.
pub struct Recognizer {
    root: PathBuf,
    threads: usize,
    engine: Option<Arc<Engine>>,
    language_id: Option<lid::Model>,
    saves_memory: bool,
}

impl Recognizer {
    /// `threads` = 0 picks a number that suits the device.
    pub fn new(root: PathBuf, threads: usize) -> Self {
        Self {
            root,
            threads: if threads == 0 {
                default_threads()
            } else {
                threads
            },
            engine: None,
            language_id: None,
            saves_memory: false,
        }
    }

    /// For processes with little memory: keeps one model at a time and, on Apple systems, whatever is
    /// big in files.
    pub fn save_memory(&mut self) {
        self.saves_memory = true;
        #[cfg(target_vendor = "apple")]
        mapped::enable();
    }

    /// Loads what the first recognition in `languages` will need, so it starts without a delay.
    pub fn preload(&mut self, languages: &[&str]) -> Result<(), String> {
        if languages.len() > 1 {
            self.language_id()?;
        }
        match languages.first() {
            Some(language) => self.engine_for(language).map(|_| ()),
            None => Ok(()),
        }
    }

    /// Recognizes 16 kHz mono audio. With several `languages` the spoken one is detected first.
    /// `vocabulary` lists names and terms to prefer when the audio is ambiguous.
    pub fn transcribe(
        &mut self,
        samples: &[f32],
        languages: &[&str],
        vocabulary: &[&str],
    ) -> Result<Transcript, String> {
        if samples.is_empty() {
            return Ok(Transcript::default());
        }
        let samples = audio::condition(samples);
        let language = match languages {
            [] => return Err("no language selected".to_owned()),
            [only] => (*only).to_owned(),
            several => match self.detect(&samples, several)? {
                Some(language) => language,
                None => return Ok(Transcript::default()),
            },
        };

        let engine = self.engine_for(&language)?;
        let mut transcription = Transcription::new(&engine.models, &language, DEFAULT_BEAM)?;
        transcription.set_context_phrases(vocabulary, DEFAULT_CONTEXT_SCORE);
        transcription.push(&samples);
        transcription.finish();
        let words: Vec<Word> = transcription.flatten().collect();
        Ok(Transcript::new(join(&words), language))
    }

    /// Which of the languages is spoken; None when nobody speaks.
    pub(crate) fn detect(
        &mut self,
        samples: &[f32],
        languages: &[&str],
    ) -> Result<Option<String>, String> {
        let detected = self.language_id()?.detect(samples, languages);
        if self.saves_memory {
            self.language_id = None;
        }
        Ok(detected.map(|(language, _)| language))
    }

    /// The language on offer that somebody spoke although it is none of `chosen`. None when that is not sure, or when
    /// it is so close to a chosen one that the detection confuses them. Takes 16 kHz mono audio.
    pub fn foreign_language(
        &mut self,
        samples: &[f32],
        chosen: &[&str],
    ) -> Result<Option<&'static str>, String> {
        let model = self.language_id()?;
        let samples = audio::condition(samples);
        let speech = model.speech(&samples).unwrap_or(samples);
        let found = if speech.len() < FOREIGN_SPEECH {
            None
        } else {
            let odds = model.predict_parallel(&speech, lid::Mode::Fast);
            let best = odds
                .iter()
                .enumerate()
                .max_by(|(_, a), (_, b)| a.total_cmp(b));
            best.filter(|(_, odds)| **odds >= FOREIGN_SURE)
                .and_then(|(best, _)| {
                    let known = model.languages();
                    let close = model.sisters(best).iter().filter_map(|&i| known.get(i));
                    foreign(known.get(best)?, close.map(String::as_str), chosen)
                })
        };
        if self.saves_memory {
            self.language_id = None;
        }
        Ok(found)
    }

    /// Frees the loaded models, for example before their files are deleted.
    pub fn unload(&mut self) {
        self.engine = None;
        self.language_id = None;
        #[cfg(target_vendor = "apple")]
        mapped::trim();
    }

    pub(crate) fn engine_for(&mut self, language: &str) -> Result<Arc<Engine>, String> {
        let candidates = packs_for(language);
        let already_best = self.engine.as_ref().is_some_and(|e| {
            candidates
                .first()
                .is_some_and(|best| best.key == e.pack.key)
        });
        if !already_best {
            let installed = store::installed(&self.root);
            let pack = candidates
                .into_iter()
                .find(|pack| installed.iter().any(|i| i.key == pack.key))
                .ok_or_else(|| format!("no language pack installed for {language}"))?;
            if self.engine.as_ref().is_none_or(|e| e.pack.key != pack.key) {
                // Two packs at once would double the memory use.
                self.engine = None;
                let files = store::pack_files(&self.root, pack);
                let mut models = Models::load_file(&files.model, &files.vad)?;
                models.set_para_file(Some(&files.paragraphs))?;
                models.set_threads(self.threads);
                self.engine = Some(Arc::new(Engine { pack, models }));
            }
        }
        self.engine
            .clone()
            .ok_or_else(|| "no language pack loaded".to_owned())
    }

    pub(crate) fn restore_engine(&mut self, engine: Arc<Engine>) {
        self.engine = Some(engine);
    }

    pub(crate) fn saves_memory(&self) -> bool {
        self.saves_memory
    }

    pub(crate) fn language_id(&mut self) -> Result<&lid::Model, String> {
        if self.language_id.is_none() {
            let shared = self.root.join("shared");
            let mut model = lid::Model::from_file(shared.join("tinylid.bin"))?;
            let vad = std::fs::read(shared.join("silero_vad.onnx")).map_err(|e| e.to_string())?;
            model.set_vad(&vad)?;
            model.set_threads(self.threads);
            self.language_id = Some(model);
        }
        self.language_id
            .as_ref()
            .ok_or_else(|| "language detection is not available".to_owned())
    }
}

/// What the catalogue calls the language that was `heard`, unless it or one of its `close` ones is chosen.
fn foreign<'a>(
    heard: &'a str,
    close: impl Iterator<Item = &'a str>,
    chosen: &[&str],
) -> Option<&'static str> {
    // Scripts and dialects sound the same.
    let base = |code: &str| code.split(['-', '_']).next().unwrap_or_default().to_owned();
    if std::iter::once(heard)
        .chain(close)
        .any(|code| chosen.iter().any(|c| base(c) == base(code)))
    {
        return None;
    }
    let offered = languages();
    let exact = offered.iter().find(|l| l.code == heard);
    let found = exact.or_else(|| offered.iter().find(|l| base(l.code) == base(heard)))?;
    Some(found.code)
}

pub(crate) fn default_threads() -> usize {
    let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
    (cores / 2).clamp(2, 4).min(cores)
}

pub(crate) fn join(words: &[Word]) -> String {
    let mut text = String::new();
    for word in words {
        let line_break = word.text.starts_with('\n');
        if !(word.join || line_break || text.is_empty() || text.ends_with('\n')) {
            text.push(' ');
        }
        text.push_str(&word.text);
    }
    text.trim().to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(text: &str, join: bool) -> Word {
        Word {
            text: text.to_owned(),
            start: 0.0,
            end: 0.1,
            join,
        }
    }

    #[test]
    fn joins_words_punctuation_and_paragraphs() {
        assert_eq!(join(&[]), "");
        let sentence = [word("Ala", false), word("ma", false), word("kota.", false)];
        assert_eq!(join(&sentence), "Ala ma kota.");
        let chinese = [word("你", true), word("好", true), word("。", true)];
        assert_eq!(join(&chinese), "你好。");
        let paragraphs = [
            word("One.", false),
            word("\n\n", false),
            word("Two.", false),
        ];
        assert_eq!(join(&paragraphs), "One.\n\nTwo.");
    }

    #[test]
    fn offers_only_what_is_new() {
        let none = std::iter::empty;
        assert_eq!(foreign("de", none(), &["pl", "en"]), Some("de"));
        assert_eq!(foreign("pl", none(), &["pl", "en"]), None);
        assert_eq!(
            foreign("no", ["da"].into_iter(), &["pl"]),
            Some("no-Bokmål")
        );
        assert_eq!(foreign("zh", ["yue"].into_iter(), &["zh-Hant"]), None);
        assert_eq!(foreign("sr", ["bs", "hr"].into_iter(), &["hr"]), None);
        assert_eq!(foreign("ku-Sorani", none(), &["en"]), Some("ku-Sorani"));
        assert_eq!(foreign("other", none(), &["en"]), None);
    }

    #[test]
    fn explains_what_is_missing() {
        let dir = tempfile::tempdir().unwrap();
        let mut recognizer = Recognizer::new(dir.path().to_owned(), 1);
        let audio = [0.1; 1600];
        let error = |r: Result<Transcript, String>| r.unwrap_err();
        assert_eq!(
            error(recognizer.transcribe(&audio, &[], &[])),
            "no language selected"
        );
        assert_eq!(
            error(recognizer.transcribe(&audio, &["pl"], &[])),
            "no language pack installed for pl"
        );
        assert!(recognizer.transcribe(&audio, &["pl", "en"], &[]).is_err());
        assert_eq!(
            recognizer.transcribe(&[], &["pl"], &[]),
            Ok(Transcript::default())
        );
    }
}
