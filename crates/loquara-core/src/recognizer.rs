//! Turning a recording into text with whichever installed pack fits its language.

use std::path::PathBuf;

use serde::Serialize;
use tinyasr::{DEFAULT_BEAM, DEFAULT_CONTEXT_SCORE, Models, Transcription, Word, lid};

use crate::audio;
use crate::catalogue::{ModelPack, packs_for};
#[cfg(target_vendor = "apple")]
use crate::mapped::load as load_file_backed;
use crate::store;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Transcript {
    pub text: String,
    /// Code of the recognized language; empty when nothing was said.
    pub language: String,
}

struct Engine {
    pack: &'static ModelPack,
    models: Models,
}

/// Keeps at most one language pack in memory and swaps it when the language changes.
pub struct Recognizer {
    root: PathBuf,
    threads: usize,
    engine: Option<Engine>,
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

    /// For processes with little memory: keeps one model at a time, outside the memory iOS counts.
    pub fn save_memory(&mut self) {
        self.saves_memory = true;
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
        let samples = audio::normalize(samples);
        let language = match languages {
            [] => return Err("no language selected".to_owned()),
            [only] => (*only).to_owned(),
            several => match self.language_id()?.detect(&samples, several) {
                Some((language, _)) => language,
                None => return Ok(Transcript::default()),
            },
        };

        if self.saves_memory {
            self.language_id = None;
        }
        let models = &self.engine_for(&language)?.models;
        let mut transcription = Transcription::new(models, &language, DEFAULT_BEAM)?;
        transcription.set_context_phrases(vocabulary, DEFAULT_CONTEXT_SCORE);
        transcription.push(&samples);
        transcription.finish();
        let words: Vec<Word> = transcription.flatten().collect();
        let text = join(&words);
        Ok(Transcript {
            language: if text.is_empty() {
                String::new()
            } else {
                language
            },
            text,
        })
    }

    /// Frees the loaded models, for example before their files are deleted.
    pub fn unload(&mut self) {
        self.engine = None;
        self.language_id = None;
    }

    fn load<T>(&self, body: impl FnOnce() -> T) -> T {
        if self.saves_memory {
            load_file_backed(body)
        } else {
            body()
        }
    }

    fn engine_for(&mut self, language: &str) -> Result<&Engine, String> {
        let loaded = self
            .engine
            .as_ref()
            .is_some_and(|e| e.pack.languages.contains(&language));
        if !loaded {
            let installed = store::installed(&self.root);
            let pack = packs_for(language)
                .into_iter()
                .find(|pack| installed.iter().any(|i| i.key == pack.key))
                .ok_or_else(|| format!("no language pack installed for {language}"))?;
            // Two packs at once would double the memory use.
            self.engine = None;
            let files = store::pack_files(&self.root, pack);
            let mut models = self.load(|| {
                let mut models = Models::load_file(&files.model, &files.vad)?;
                models.set_para_file(Some(&files.paragraphs))?;
                Ok::<_, String>(models)
            })?;
            models.set_threads(self.threads);
            self.engine = Some(Engine { pack, models });
        }
        self.engine
            .as_ref()
            .ok_or_else(|| "no language pack loaded".to_owned())
    }

    fn language_id(&mut self) -> Result<&lid::Model, String> {
        if self.language_id.is_none() {
            let shared = self.root.join("shared");
            let vad = std::fs::read(shared.join("silero_vad.onnx")).map_err(|e| e.to_string())?;
            let mut model = self.load(|| {
                let mut model = lid::Model::from_file(shared.join("tinylid.bin"))?;
                model.set_vad(&vad)?;
                Ok::<_, String>(model)
            })?;
            model.set_threads(self.threads);
            self.language_id = Some(model);
        }
        self.language_id
            .as_ref()
            .ok_or_else(|| "language detection is not available".to_owned())
    }
}

#[cfg(not(target_vendor = "apple"))]
fn load_file_backed<T>(body: impl FnOnce() -> T) -> T {
    body()
}

fn default_threads() -> usize {
    let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
    (cores / 2).clamp(2, 4).min(cores)
}

fn join(words: &[Word]) -> String {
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
