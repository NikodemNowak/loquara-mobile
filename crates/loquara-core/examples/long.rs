//! Hours of speech through a stream, as fast as it goes: does the work or the memory grow?
//!
//! ```sh
//! cargo run --release --example long -- <models> <languages> <minutes> <recording.wav>...
//! ```
//!
//! Repeats the recordings with pauses between them. Prints a line for every ten minutes of sound, and
//! the text to the error output.

#![allow(clippy::restriction, clippy::pedantic)]

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use loquara_core::recognizer::Recognizer;
use loquara_core::stream::Stream;

const SECOND: usize = 16_000;

/// 16-bit mono 16 kHz WAV with a plain 44-byte header.
fn wav(path: &str) -> Vec<f32> {
    std::fs::read(path).unwrap()[44..]
        .as_chunks::<2>()
        .0
        .iter()
        .map(|b| f32::from(i16::from_le_bytes(*b)) / 32_768.0)
        .collect()
}

#[cfg(windows)]
mod process {
    use std::ffi::c_void;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> *mut c_void;
        fn GetProcessTimes(
            p: *mut c_void,
            a: *mut u64,
            b: *mut u64,
            k: *mut u64,
            u: *mut u64,
        ) -> i32;
        fn K32GetProcessMemoryInfo(p: *mut c_void, counters: *mut [usize; 9], size: u32) -> i32;
    }

    /// Seconds of processor time.
    pub fn time() -> f64 {
        let (mut a, mut b, mut k, mut u) = (0, 0, 0, 0);
        unsafe { GetProcessTimes(GetCurrentProcess(), &mut a, &mut b, &mut k, &mut u) };
        (k + u) as f64 / 1e7
    }

    /// Private memory in MB.
    pub fn memory() -> f64 {
        let mut counters = [0; 9];
        let size = size_of_val(&counters) as u32;
        unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, size) };
        counters[8] as f64 / 1_048_576.0
    }
}

#[cfg(unix)]
mod process {
    #[cfg(target_os = "linux")]
    fn statistics() -> Vec<f64> {
        let all = std::fs::read_to_string("/proc/self/stat").unwrap();
        let after_name = all.rsplit(')').next().unwrap();
        after_name
            .split_whitespace()
            .map(|n| n.parse().unwrap_or(0.0))
            .collect()
    }

    /// Seconds of processor time.
    #[cfg(target_os = "linux")]
    pub fn time() -> f64 {
        let all = statistics();
        (all[11] + all[12]) / 100.0
    }

    /// Resident memory in MB.
    #[cfg(target_os = "linux")]
    pub fn memory() -> f64 {
        statistics()[21] * 4096.0 / 1_048_576.0
    }

    #[cfg(not(target_os = "linux"))]
    fn ps(what: &str) -> String {
        let id = std::process::id().to_string();
        let out = std::process::Command::new("ps")
            .args(["-o", what, "-p", &id])
            .output();
        String::from_utf8(out.unwrap().stdout)
            .unwrap()
            .trim()
            .to_owned()
    }

    #[cfg(not(target_os = "linux"))]
    pub fn time() -> f64 {
        ps("time=")
            .split(':')
            .fold(0.0, |all, n| all * 60.0 + n.parse::<f64>().unwrap_or(0.0))
    }

    #[cfg(not(target_os = "linux"))]
    pub fn memory() -> f64 {
        ps("rss=").parse::<f64>().unwrap_or(0.0) / 1024.0
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [root, languages, minutes, recordings @ ..] = args.as_slice() else {
        panic!("<models> <languages> <minutes> <recording.wav>...");
    };
    let languages: Vec<&str> = languages.split(',').collect();
    let minutes: usize = minutes.parse().unwrap();
    let recordings: Vec<Vec<f32>> = recordings.iter().map(|path| wav(path)).collect();

    let recognizer = Arc::new(Mutex::new(Recognizer::new(Path::new(root).into(), 0)));
    let mut stream = Stream::start(recognizer, &languages, &[]).unwrap();
    let (mut heard, mut shown, mut parts, mut phrases) = (0, 0, 0, 0);
    let (mut time, mut start) = (process::time(), Instant::now());
    println!("minutes, seconds, processor seconds, MB, phrases, parts");
    'all: for index in 0.. {
        // From a breath to a slide being changed.
        let pause = [6, 15, 9, 30, 12, 60][index % 6] * SECOND / 10;
        let mut sound = recordings[index % recordings.len()].clone();
        // The hiss of a room, not digital silence.
        let hiss = |i: usize| ((i * 7919) % 101) as f32 / 101.0 * 0.002 - 0.001;
        sound.extend((0..pause).map(hiss));
        for piece in sound.chunks(SECOND / 10) {
            let mut update = stream.push(piece).unwrap();
            heard += piece.len();
            loop {
                phrases += update.phrases.len();
                parts += update.parts.len();
                if update.waiting < 10.0 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(5));
                update = stream.push(&[]).unwrap();
            }
            let minute = heard / SECOND / 60;
            if minute >= shown + 10 {
                shown = minute;
                let now = process::time();
                println!(
                    "{minute}, {:.1}, {:.1}, {:.1}, {phrases}, {parts}",
                    start.elapsed().as_secs_f64(),
                    now - time,
                    process::memory()
                );
                (time, start) = (now, Instant::now());
            }
            if minute >= minutes {
                break 'all;
            }
        }
    }
    let end = Instant::now();
    let text = stream.finish().unwrap().text;
    println!(
        "end: {:.0} ms, {} words, {:.1} MB",
        end.elapsed().as_secs_f64() * 1000.0,
        text.split_whitespace().count(),
        process::memory()
    );
    eprintln!("{text}");
}
