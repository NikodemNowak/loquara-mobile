//! End-to-end check against the real model. Not part of the default run:
//!
//! LOQUARA_MODEL_DIR=<dir> LOQUARA_AUDIO=<16 kHz mono f32le file> \
//!   cargo test --release -p loquara-core --test real_model -- --ignored --nocapture

use std::path::PathBuf;
use std::time::Instant;

use loquara_core::{LoquaraEngine, VAD_FILE, WEIGHTS_FILE, download_pack, is_pack_installed};

#[test]
#[ignore = "downloads ~32 MiB and needs an audio file"]
fn transcribes_audio_repeatedly() {
    let dir = PathBuf::from(std::env::var("LOQUARA_MODEL_DIR").expect("LOQUARA_MODEL_DIR"));
    let raw = std::fs::read(std::env::var("LOQUARA_AUDIO").expect("LOQUARA_AUDIO")).unwrap();
    let samples: Vec<f32> = raw
        .chunks_exact(4)
        .map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]]))
        .collect();

    if !is_pack_installed("tinyasr-pl", &dir) {
        download_pack("tinyasr-pl", &dir, |_, _| {}).unwrap();
    }
    let t = Instant::now();
    assert!(is_pack_installed("tinyasr-pl", &dir));
    println!("installed check: {:?}", t.elapsed());

    let t = Instant::now();
    let mut engine = LoquaraEngine::load(&dir.join(WEIGHTS_FILE), &dir.join(VAD_FILE), 0).unwrap();
    println!("load: {:?}", t.elapsed());

    let mut first = None;
    for vocab in ["", "", "Loquara, Kraków"] {
        engine.set_context(vocab);
        let t = Instant::now();
        let text = engine.transcribe(&samples, 0).unwrap();
        println!("{} s audio in {:?}: {}", samples.len() / 16_000, t.elapsed(), text.chars().take(300).collect::<String>());
        if vocab.is_empty() {
            assert_eq!(first.get_or_insert_with(|| text.clone()), &text, "decoding must be deterministic");
        }
    }

    // Odd inputs must neither fail nor invent text.
    for n in [0, 1, 159, 639, 641, 3_199, 16_000] {
        assert_eq!(engine.transcribe(&vec![0.0; n], 0).unwrap(), "");
    }
}
