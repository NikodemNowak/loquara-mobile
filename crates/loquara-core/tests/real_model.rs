//! Checks against the real models. They download up to 80 MB, so they only run on request:
//!
//! ```sh
//! LOQUARA_MODELS=<dir> cargo test --release --test real_model -- --ignored --nocapture
//! ```

use std::path::PathBuf;

use loquara_core::recognizer::{Recognizer, Transcript};
use loquara_core::store;

/// 16-bit mono 16 kHz WAV with a plain 44-byte header.
fn wav(name: &str) -> Vec<f32> {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/audio")
        .join(name);
    std::fs::read(path).unwrap()[44..]
        .as_chunks::<2>()
        .0
        .iter()
        .map(|b| f32::from(i16::from_le_bytes(*b)) / 32_768.0)
        .collect()
}

#[test]
#[ignore = "downloads the models"]
fn recognizes_and_switches_languages() {
    let root = PathBuf::from(std::env::var("LOQUARA_MODELS").expect("LOQUARA_MODELS"));
    for pack in ["pl-cs-sk", "en-es-it-pt"] {
        store::download(&root, pack, |_, _| true).unwrap();
    }
    assert_eq!(store::installed(&root).len(), 2);

    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let mut recognizer = Recognizer::new(root, 0);
    recognizer.preload(&["pl", "en"]).unwrap();

    let mut check = |audio: &[f32], languages: &[&str], expected: &str| {
        let started = std::time::Instant::now();
        let result = recognizer.transcribe(audio, languages, &[]).unwrap();
        println!("{languages:?} {:?} {result:?}", started.elapsed());
        assert_eq!(result.language, expected);
        assert!(result.text.split_whitespace().count() > 5);
        result.text
    };
    let first = check(&polish, &["pl"], "pl");
    assert_eq!(check(&polish, &["pl", "en"], "pl"), first);
    check(&english, &["pl", "en"], "en");
    check(&english, &["pl", "cs", "de", "en"], "en");
    assert_eq!(check(&polish, &["en", "pl"], "pl"), first);
    let quiet: Vec<f32> = polish.iter().map(|s| s * 0.03).collect();
    check(&quiet, &["pl", "en"], "pl");

    for silence in [1, 159, 641, 48_000] {
        for languages in [&["pl"][..], &["pl", "en"]] {
            let result = recognizer.transcribe(&vec![0.0; silence], languages, &[]);
            assert_eq!(result, Ok(Transcript::default()));
        }
    }
}
