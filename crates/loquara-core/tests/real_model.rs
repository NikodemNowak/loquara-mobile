//! Checks against the real models. They download up to 80 MB, so they only run on request:
//!
//! ```sh
//! LOQUARA_MODELS=<dir> cargo test --release --test real_model -- --ignored --nocapture
//! ```
#![allow(clippy::restriction)]

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use loquara_core::recognizer::{Recognizer, Transcript};
use loquara_core::store;
use loquara_core::stream::{Part, Stream};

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

/// The directory with the models. Tests that run at the same time download them only once.
fn models() -> PathBuf {
    static DOWNLOAD: Mutex<()> = Mutex::new(());
    let _one_at_a_time = DOWNLOAD.lock();
    let root = PathBuf::from(std::env::var("LOQUARA_MODELS").expect("LOQUARA_MODELS"));
    for pack in ["pl-cs-sk", "en-es-it-pt"] {
        store::download(&root, pack, |_, _| true).unwrap();
    }
    root
}

#[test]
#[ignore = "downloads the models"]
fn recognizes_and_switches_languages() {
    let root = models();
    assert!(store::installed(&root).len() >= 2);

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

/// Streams the audio in pieces of that size. Checks that the phrases make up the text.
fn stream(
    recognizer: &Arc<Mutex<Recognizer>>,
    audio: &[f32],
    piece: usize,
    languages: &[&str],
) -> Transcript {
    let mut stream = Stream::start(recognizer.clone(), languages, &[]).unwrap();
    let mut phrases = Vec::new();
    for samples in audio.chunks(piece) {
        phrases.extend(stream.push(samples).unwrap().phrases);
    }
    let result = stream.finish().unwrap();
    println!("{phrases:?} {result:?}");
    let words: Vec<&str> = result.text.split_whitespace().collect();
    assert!(words.join(" ").starts_with(&phrases.join(" ")));
    result
}

#[test]
#[ignore = "downloads the models"]
fn recognizes_while_somebody_speaks() {
    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let mut recognizer = Recognizer::new(models(), 0);
    // The iOS keyboard does this.
    recognizer.save_memory();
    let expected = recognizer.transcribe(&polish, &["pl"], &[]).unwrap();
    let recognizer = Arc::new(Mutex::new(recognizer));

    for piece in [333, 1600, polish.len()] {
        assert_eq!(stream(&recognizer, &polish, piece, &["pl"]), expected);
        assert_eq!(stream(&recognizer, &polish, piece, &["pl", "en"]), expected);
    }
    let result = stream(&recognizer, &english, 1600, &["pl", "en"]);
    assert_eq!(result.language, "en");

    // Longer than a session lasts without speech, before, between and after the sentences.
    let mut audio = vec![0.0; 40 * 16_000];
    for _ in 0..2 {
        audio.extend(&polish);
        audio.resize(audio.len() + 40 * 16_000, 0.0);
    }
    for languages in [&["pl"][..], &["pl", "en"]] {
        let result = stream(&recognizer, &audio, 1600, languages);
        assert_eq!(result.text, format!("{0}\n\n{0}", expected.text));
    }
    let silence = vec![0.0; 40 * 16_000];
    for languages in [&["pl"][..], &["pl", "en"]] {
        let result = stream(&recognizer, &silence, 1600, languages);
        assert_eq!(result, Transcript::default());
    }
}

#[test]
#[ignore = "downloads the models"]
fn a_dropped_stream_stops_soon() {
    let audio: Vec<f32> = wav("pl.wav").repeat(100);
    let recognizer = Arc::new(Mutex::new(Recognizer::new(models(), 0)));
    let mut stream = Stream::start(recognizer, &["pl"], &[]).unwrap();
    let mut update = stream.push(&audio).unwrap();
    // It is at work now, with most of the audio still ahead.
    while update.phrases.is_empty() {
        std::thread::sleep(std::time::Duration::from_millis(5));
        update = stream.push(&[]).unwrap();
    }
    let started = std::time::Instant::now();
    drop(stream);
    println!("{:?}", started.elapsed());
    assert!(started.elapsed().as_secs() < 5);
}

#[test]
#[ignore = "downloads the models"]
fn shows_text_before_it_is_final() {
    let recognizer = Arc::new(Mutex::new(Recognizer::new(models(), 0)));
    let mut audio = wav("pl.wav");
    // A pause makes it final.
    audio.resize(audio.len() + 4 * 16_000, 0.0);
    for languages in [&["pl"][..], &["pl", "en"], &["en", "pl"]] {
        let mut stream = Stream::start(recognizer.clone(), languages, &[]).unwrap();
        let mut longest = String::new();
        let mut phrases = Vec::new();
        for samples in audio.chunks(1600) {
            // Twice as fast as speech. A stream that falls behind shows less.
            std::thread::sleep(std::time::Duration::from_millis(50));
            let update = stream.push(samples).unwrap();
            assert_eq!(update.tentative.trim(), update.tentative);
            if !update.phrases.is_empty() {
                assert_eq!(update.tentative, "");
            }
            if update.tentative.len() > longest.len() {
                longest = update.tentative;
            }
            phrases.extend(update.phrases);
        }
        println!("{longest:?} {phrases:?}");
        assert!(longest.starts_with("Jakiekolwiek korekty"));
        assert_eq!(phrases.len(), 1);
        assert_eq!(stream.finish().unwrap().text, phrases[0]);
    }
}

#[test]
#[ignore = "downloads the models"]
fn a_long_recording_can_go_on_after_a_crash() {
    let recognizer = Arc::new(Mutex::new(Recognizer::new(models(), 0)));
    let mut audio = Vec::new();
    while audio.len() < 12 * 60 * 16_000 {
        audio.extend(wav("pl.wav"));
        audio.resize(audio.len() + 16_000, 0.0);
    }
    let listen = |audio: &[f32], languages: &[&str]| {
        let mut stream = Stream::start(recognizer.clone(), languages, &[]).unwrap();
        let mut parts = Vec::new();
        for samples in audio.chunks(1600) {
            let mut update = stream.push(samples).unwrap();
            parts.append(&mut update.parts);
            while update.waiting > 5.0 {
                std::thread::sleep(std::time::Duration::from_millis(5));
                update = stream.push(&[]).unwrap();
                parts.append(&mut update.parts);
            }
        }
        (parts, stream.finish().unwrap().text)
    };
    for languages in [&["pl"][..], &["pl", "en"]] {
        let (parts, text) = listen(&audio, languages);
        assert_eq!(parts.len(), 2);
        // Whole ones but for the first word, which now and then loses a letter.
        let sentences = |text: &str| {
            text.matches("korekty lub żądania powinny trafiać najpierw do biura podróży, a nie bezpośrednio do hotelu.").count()
        };
        assert_eq!(
            sentences(&text),
            audio.len() / (wav("pl.wav").len() + 16_000),
            "{text}"
        );
        let mut known = Vec::new();
        for part in &parts {
            assert_eq!(part.language, "pl");
            known.push(part.text.clone());
            let start = known.join("\n\n");
            assert!(text.starts_with(&start));
            // Everything after the part, and nothing of it again.
            let (_, rest) = listen(&audio[part.end..], &["pl"]);
            assert_eq!(
                sentences(&start) + sentences(&rest),
                sentences(&text),
                "{rest}"
            );
        }
    }
}

/// Streams `audio` in 100 ms chunks, draining queued updates before finishing so parts emitted
/// near the end of the recording are observed. Checks that final phrases never change.
fn stream_with_parts(
    recognizer: &Arc<Mutex<Recognizer>>,
    audio: &[f32],
    languages: &[&str],
) -> (Transcript, Vec<Part>, Vec<String>) {
    let mut stream = Stream::start(recognizer.clone(), languages, &[]).unwrap();
    let mut phrases = Vec::new();
    let mut parts = Vec::new();
    for samples in audio.chunks(1600) {
        let mut update = stream.push(samples).unwrap();
        phrases.append(&mut update.phrases);
        parts.append(&mut update.parts);
        while update.waiting > 2.0 {
            std::thread::sleep(std::time::Duration::from_millis(2));
            update = stream.push(&[]).unwrap();
            phrases.append(&mut update.phrases);
            parts.append(&mut update.parts);
        }
    }
    loop {
        let mut update = stream.push(&[]).unwrap();
        phrases.append(&mut update.phrases);
        parts.append(&mut update.parts);
        if update.waiting == 0.0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
    std::thread::sleep(std::time::Duration::from_millis(150));
    let mut update = stream.push(&[]).unwrap();
    phrases.append(&mut update.phrases);
    parts.append(&mut update.parts);
    let result = stream.finish().unwrap();
    let flat_text = result.text.split_whitespace().collect::<Vec<_>>().join(" ");
    let flat_phrases = phrases
        .join(" ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    assert!(
        flat_text.starts_with(&flat_phrases),
        "final phrases changed!\n  phrases={flat_phrases:?}\n  text={flat_text:?}"
    );
    let mut langs: Vec<String> = parts.iter().map(|p| p.language.clone()).collect();
    if langs.last().map(String::as_str) != Some(result.language.as_str())
        && !result.language.is_empty()
    {
        langs.push(result.language.clone());
    }
    (result, parts, langs)
}

#[test]
#[ignore = "downloads the models"]
fn switches_language_while_speaking() {
    let root = models();
    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let recognizer = Arc::new(Mutex::new(Recognizer::new(root, 0)));

    for pause in [16_000usize, 0] {
        let mut audio = polish.clone();
        audio.resize(audio.len() + pause, 0.0);
        audio.extend(&english);
        audio.resize(audio.len() + pause, 0.0);
        audio.extend(&polish);
        let (result, parts, langs) = stream_with_parts(&recognizer, &audio, &["pl", "en"]);
        println!(
            "pl->en->pl pause={pause} langs={langs:?} text={:?}",
            result.text
        );
        assert_eq!(langs, vec!["pl", "en", "pl"]);
        assert!(!result.text.contains("\n\n"), "{}", result.text);
        assert!(parts.iter().all(|p| p.continues), "{parts:?}");
        assert!(result.text.contains("biura podróży"), "{}", result.text);
        assert!(result.text.contains("satellite"), "{}", result.text);
    }
}

#[test]
#[ignore = "downloads the models"]
fn short_sentence_in_another_language_does_not_duplicate() {
    let root = models();
    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let recognizer = Arc::new(Mutex::new(Recognizer::new(root, 0)));
    // 1.3 s of pure Polish speech from `pl.wav` (leading silence ends at 1.0 s), placed after a
    // 3 s pause so Trigger A is pending when it commits.
    let short_pl = &polish[16_000..36_800];
    let mut audio = english.clone();
    audio.resize(audio.len() + 3 * 16_000, 0.0);
    audio.extend_from_slice(short_pl);
    audio.resize(audio.len() + 3 * 16_000, 0.0);
    audio.extend(&english);
    let (result, parts, langs) = stream_with_parts(&recognizer, &audio, &["en", "pl"]);
    println!("short_pl langs={langs:?} text={:?}", result.text);
    assert_eq!(langs, vec!["en", "pl", "en"]);
    assert!(!result.text.contains("\n\n"), "{}", result.text);
    assert!(parts.iter().all(|p| p.continues), "{parts:?}");
    let first_part = parts.first().map_or("", |p| p.text.as_str());
    let tail = first_part.split("satellite").nth(1).unwrap_or("");
    // Nothing from the Polish phrase may leak into the first English part before switching.
    assert!(
        tail.split_whitespace().count() <= 1,
        "wrong-language text leaked into first part: {first_part:?}"
    );
}

#[test]
#[ignore = "downloads the models"]
fn missing_candidate_pack_keeps_current_language() {
    let root = models();
    let only_pl = tempfile::tempdir().unwrap();
    // Copy only shared files and `pl-cs-sk` so switching to `en` fails to load its pack.
    for dir in ["shared", "pl-cs-sk"] {
        let dst = only_pl.path().join(dir);
        std::fs::create_dir_all(&dst).unwrap();
        for entry in std::fs::read_dir(root.join(dir)).unwrap() {
            let entry = entry.unwrap();
            std::fs::copy(entry.path(), dst.join(entry.file_name())).unwrap();
        }
    }
    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let mut audio = polish.clone();
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&english);
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&polish);
    let recognizer = Arc::new(Mutex::new(Recognizer::new(only_pl.path().to_owned(), 0)));
    let (result, _parts, langs) = stream_with_parts(&recognizer, &audio, &["pl", "en"]);
    println!("missing_pack langs={langs:?} text={:?}", result.text);
    assert_eq!(result.language, "pl");
    assert_eq!(langs, vec!["pl"]);
    assert!(result.text.contains("biura podróży"), "{}", result.text);
}

#[test]
#[ignore = "downloads the models"]
fn save_memory_disables_live_switching() {
    let root = models();
    let (polish, english) = (wav("pl.wav"), wav("en.wav"));
    let mut audio = polish.clone();
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&english);
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&polish);
    let mut recognizer = Recognizer::new(root, 0);
    recognizer.save_memory();
    let recognizer = Arc::new(Mutex::new(recognizer));
    let (result, _parts, langs) = stream_with_parts(&recognizer, &audio, &["pl", "en"]);
    println!("save_memory langs={langs:?} text={:?}", result.text);
    assert_eq!(langs, vec!["pl"]);
    assert!(result.text.contains("biura podróży"), "{}", result.text);
}

#[test]
#[ignore = "downloads the models"]
fn switches_between_english_and_arabic() {
    let root = models();
    store::download(&root, "ar", |_, _| true).unwrap();
    let (english, arabic) = (wav("en.wav"), wav("ar.wav"));
    let recognizer = Arc::new(Mutex::new(Recognizer::new(root, 0)));

    let mut audio = english.clone();
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&arabic);
    audio.resize(audio.len() + 16_000, 0.0);
    audio.extend(&english);
    let (result, parts, langs) = stream_with_parts(&recognizer, &audio, &["en", "ar"]);
    println!("en->ar->en langs={langs:?} text={:?}", result.text);
    assert_eq!(langs, vec!["en", "ar", "en"]);
    assert!(!result.text.contains("\n\n"), "{}", result.text);
    assert!(parts.iter().all(|p| p.continues), "{parts:?}");
    assert!(result.text.contains("satellite"), "{}", result.text);
    assert!(result.text.contains("القطار"), "{}", result.text);
}

#[test]
#[ignore = "downloads the models"]
fn switches_from_arabic_to_english() {
    let root = models();
    store::download(&root, "ar", |_, _| true).unwrap();
    let (arabic, english) = (wav("ar.wav"), wav("en.wav"));
    let recognizer = Arc::new(Mutex::new(Recognizer::new(root, 0)));

    for pause in [16_000usize, 0] {
        let mut audio = arabic.clone();
        audio.resize(audio.len() + pause, 0.0);
        audio.extend(&english);
        let (result, parts, langs) = stream_with_parts(&recognizer, &audio, &["ar", "en"]);
        println!(
            "ar->en pause={pause} langs={langs:?} text={:?}",
            result.text
        );
        assert_eq!(langs, vec!["ar", "en"]);
        assert!(!result.text.contains("\n\n"), "{}", result.text);
        assert!(parts.iter().all(|p| p.continues), "{parts:?}");
        assert!(result.text.contains("القطار"), "{}", result.text);
        assert!(result.text.contains("satellite"), "{}", result.text);
    }
}

#[test]
#[ignore = "downloads the models"]
fn finds_a_language_that_nobody_chose() {
    let root = models();
    let mut recognizer = Recognizer::new(root, 0);
    for (spoken, chosen, expected) in [
        ("de", ["pl", "en"], Some("de")),
        ("en", ["pl", "ar"], Some("en")),
        ("pl", ["de", "en"], Some("pl")),
        ("pl", ["pl", "en"], None),
        ("en", ["pl", "en"], None),
        ("de", ["pl", "de"], None),
    ] {
        let found = recognizer.foreign_language(&wav(&format!("{spoken}.wav")), &chosen);
        assert_eq!(found, Ok(expected), "{spoken} with {chosen:?}");
    }
    let short = wav("de.wav")
        .into_iter()
        .take(2 * 16_000)
        .collect::<Vec<_>>();
    assert_eq!(recognizer.foreign_language(&short, &["pl"]), Ok(None));
}
