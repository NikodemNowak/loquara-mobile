#![allow(clippy::restriction)]

use loquara_core::{recognizer::Recognizer, store, stream::Stream};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
#[cfg(target_vendor = "apple")]
unsafe extern "C" {
    fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut u64) -> i32;
    fn getpid() -> i32;
}
#[cfg(target_vendor = "apple")]
fn footprint() -> (f64, f64) {
    let mut b = [0u64; 64];
    unsafe { assert_eq!(proc_pid_rusage(getpid(), 4, b.as_mut_ptr()), 0) };
    (b[2 + 7] as f64 / 1048576.0, b[2 + 28] as f64 / 1048576.0)
}
/// Only Apple systems count memory this way.
#[cfg(not(target_vendor = "apple"))]
fn footprint() -> (f64, f64) {
    (f64::NAN, f64::NAN)
}
fn show(what: &str) {
    let (now, peak) = footprint();
    println!("MEM {what:28} now {now:6.1} MB  peak {peak:6.1} MB");
}
fn live(recognizer: Recognizer, langs: &[&str], samples: &[f32]) {
    let recognizer = Arc::new(Mutex::new(recognizer));
    let mut stream = Stream::start(recognizer.clone(), langs, &[]).unwrap();
    let start = Instant::now();
    let mut first = None;
    for (index, piece) in samples.chunks(1600).enumerate() {
        let update = stream.push(piece).unwrap();
        if first.is_none() && !(update.phrases.is_empty() && update.tentative.is_empty()) {
            first = Some(start.elapsed());
        }
        if index % 100 == 99 {
            show("live");
        }
        let end = Duration::from_millis(100 * (index as u64 + 1));
        std::thread::sleep(end.saturating_sub(start.elapsed()));
    }
    let end = Instant::now();
    let out = stream.finish().unwrap();
    println!(
        "live: first words {first:?}, rest {:?}, {} chars",
        end.elapsed(),
        out.text.len()
    );
    drop(stream);
    recognizer.lock().unwrap().unload();
    show("unloaded");
}
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let root = Path::new(&a[1]);
    for p in ["pl-cs-sk", "en-es-it-pt"] {
        store::download(root, p, |_, _| true).unwrap();
    }
    if a.len() < 6 {
        return;
    }
    let (frugal, langs, secs, threads) = (
        a[2] == "1",
        &a[3],
        a[4].parse::<usize>().unwrap(),
        a[5].parse().unwrap(),
    );
    println!("--- save_memory={frugal} langs={langs} {secs}s threads={threads}");
    let wav = std::fs::read("crates/loquara-core/tests/audio/pl.wav").unwrap();
    let clip: Vec<f32> = wav[44..]
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0)
        .collect();
    let samples: Vec<f32> = clip.iter().copied().cycle().take(secs * 16000).collect();
    show("start");
    let mut r = Recognizer::new(root.into(), threads);
    if frugal {
        r.save_memory();
    }
    let langs: Vec<&str> = langs.split(',').collect();
    if a.get(6).is_some_and(|a| a == "live") {
        return live(r, &langs, &samples);
    }
    let t = std::time::Instant::now();
    r.preload(&langs).unwrap();
    println!("load {:?}", t.elapsed());
    show("loaded");
    let t = std::time::Instant::now();
    let out = r.transcribe(&samples, &langs, &[]).unwrap();
    println!(
        "recognize {:?} {} chars {}",
        t.elapsed(),
        out.text.len(),
        out.language
    );
    show("recognized");
    r.unload();
    show("unloaded");
}
