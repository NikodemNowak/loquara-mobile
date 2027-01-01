//! Recognizes one recording several times and prints how long it took. `run.mjs` builds this file against two engines.
//!
//! compare <live|full> <model.tzf> <silero_vad.onnx> <16 kHz mono 16-bit .wav> <language> <threads> <passes>
//!
//! First the milliseconds it took to load the models, then one line per pass: milliseconds, a tab, the text.
//! `live` hands over 100 ms of sound at a time, as fast as the engine takes it. The clock of the session stands still,
//! so every engine refreshes its text at the same places, however fast it is.

use std::time::Instant;
use tinyasr::{DEFAULT_BEAM, Event, Models, Options, Session, Transcription, Word};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [mode, model, vad, wav, language, threads, passes] = &args[..] else {
        eprintln!("compare <live|full> <model.tzf> <silero_vad.onnx> <recording.wav> <language> <threads> <passes>");
        std::process::exit(2);
    };
    let sound: Vec<f32> = std::fs::read(wav).expect("recording")[44..]
        .chunks_exact(2)
        .map(|b| f32::from(i16::from_le_bytes([b[0], b[1]])) / 32768.0)
        .collect();
    let start = Instant::now();
    let mut models = Models::load_file(model, vad).expect("model");
    println!("{:.2}", start.elapsed().as_secs_f64() * 1e3);
    models.set_threads(threads.parse().expect("threads"));
    for _ in 0..passes.parse::<usize>().expect("passes") {
        let start = Instant::now();
        let mut words: Vec<Word> = Vec::new();
        if mode == "live" {
            let options = Options { clock: Some(Box::new(|| 0.0)), ..Default::default() };
            let mut session = Session::new(&models, language, options).expect("session");
            let mut keep = |events: Vec<Event>| {
                for event in events {
                    if let Event::Commit(new) = event {
                        words.extend(new);
                    }
                }
            };
            sound.chunks(1600).for_each(|part| keep(session.push(part)));
            keep(session.finish());
        } else {
            let mut all = Transcription::new(&models, language, DEFAULT_BEAM).expect("transcription");
            all.push(&sound);
            all.finish();
            words.extend(all.by_ref().flatten());
        }
        let time = start.elapsed().as_secs_f64() * 1e3;
        let text: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        println!("{time:.2}\t{}", text.join(" "));
    }
}
