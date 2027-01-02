//! Live dictation through `Stream`, for the ARM workflow.
//!
//! ```text
//! cargo run --release --example live -- download <models>
//! cargo run --release --example live -- kernel <models>
//! cargo run --release --example live -- time <models> <fleurs> <lang> <n> <threads>
//! cargo run --release --example live -- texts <models> <fleurs> <lang> <n> <threads> <out.tsv>
//! ```

#![allow(clippy::restriction)]

use std::collections::BTreeSet;
use std::env;
use std::fs::{self, File};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use loquara_core::recognizer::Recognizer;
use loquara_core::store;
use loquara_core::stream::Stream;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let a: Vec<&str> = args.iter().map(String::as_str).collect();
    match a.as_slice() {
        ["download", models] => download(models),
        ["kernel", models] => kernel(models),
        ["time", models, fleurs, lang, n, threads] => {
            time_run(
                models,
                fleurs,
                lang,
                n.parse().unwrap(),
                threads.parse().unwrap(),
            );
        }
        ["texts", models, fleurs, lang, n, threads, out] => {
            texts(
                models,
                fleurs,
                lang,
                n.parse().unwrap(),
                threads.parse().unwrap(),
                out,
            );
        }
        _ => {
            eprintln!("see the top of live.rs");
            std::process::exit(2);
        }
    }
}

fn download(models: &str) {
    let root = PathBuf::from(models);
    fs::create_dir_all(&root).unwrap();
    for pack in ["pl-cs-sk", "en-es-it-pt"] {
        store::download(&root, pack, |_, _| true).unwrap();
    }
}

fn kernel(models: &str) {
    let t = Instant::now();
    let report = loquara_core::kernel::choose(Path::new(models), "arm-live");
    println!("{report}");
    println!("choose_kernel {:.3} ms", t.elapsed().as_secs_f64() * 1e3);
}

fn texts(models: &str, fleurs: &str, lang: &str, n: usize, threads: usize, out: &str) {
    let clips = load_clips(fleurs, lang, n);
    let rec = recognizer(models, threads);
    let mut f = File::create(out).unwrap();
    for c in &clips {
        let text = dictate(&rec, &c.samples, lang);
        writeln!(f, "{}\t{}", c.id, text.replace(['\t', '\n'], " ")).unwrap();
    }
}

fn time_run(models: &str, fleurs: &str, lang: &str, n: usize, threads: usize) {
    let clips = load_clips(fleurs, lang, n);
    let rec = recognizer(models, threads);
    let _ = dictate(&rec, &clips[0].samples, lang);
    let cpu0 = cpu_secs();
    let t0 = Instant::now();
    let mut audio = 0.0f64;
    for c in &clips {
        let _ = dictate(&rec, &c.samples, lang);
        audio += c.samples.len() as f64 / 16_000.0;
    }
    let wall = t0.elapsed().as_secs_f64();
    let cpu = cpu_secs() - cpu0;
    println!(
        "time lang={lang} n={} threads={threads} wall={wall:.4} cpu={cpu:.4} audio={audio:.2}",
        clips.len()
    );
}

fn recognizer(models: &str, threads: usize) -> Arc<Mutex<Recognizer>> {
    let mut r = Recognizer::new(PathBuf::from(models), threads);
    r.preload(&["pl", "en"]).expect("preload");
    Arc::new(Mutex::new(r))
}

fn dictate(rec: &Arc<Mutex<Recognizer>>, samples: &[f32], lang: &str) -> String {
    let mut stream = Stream::start(rec.clone(), &[lang], &[]).unwrap();
    for chunk in samples.chunks(1600) {
        stream.push(chunk).unwrap();
    }
    stream.finish().unwrap().text
}

struct Clip {
    id: String,
    samples: Vec<f32>,
}

fn load_clips(fleurs: &str, lang: &str, n: usize) -> Vec<Clip> {
    let (folder, tsv) = match lang {
        "pl" => ("pl_pl", "pl_pl-test.tsv"),
        "en" => ("en_us", "en_us-test.tsv"),
        other => panic!("lang {other}"),
    };
    let root = Path::new(fleurs);
    let wav_dir = root.join(folder).join("test");
    let file = File::open(root.join(tsv)).unwrap();
    let mut out = Vec::new();
    let mut seen = BTreeSet::new();
    for line in BufReader::new(file).lines() {
        let line = line.unwrap();
        let cols: Vec<&str> = line.split('\t').collect();
        if cols.len() < 2 || !seen.insert(cols[1].to_string()) {
            continue;
        }
        let path = wav_dir.join(cols[1]);
        if !path.exists() {
            continue;
        }
        out.push(Clip {
            id: cols[1].trim_end_matches(".wav").to_string(),
            samples: read_wav(&path),
        });
        if out.len() >= n {
            break;
        }
    }
    assert_eq!(out.len(), n, "need {n} clips for {lang}");
    out
}

fn read_wav(path: &Path) -> Vec<f32> {
    let b = fs::read(path).unwrap();
    assert!(b.len() >= 44 && &b[0..4] == b"RIFF" && &b[8..12] == b"WAVE");
    let mut i = 12;
    let mut fmt = 0u16;
    let mut bits = 0u16;
    let mut data = &[][..];
    while i + 8 <= b.len() {
        let id = &b[i..i + 4];
        let sz = u32::from_le_bytes(b[i + 4..i + 8].try_into().unwrap()) as usize;
        let body = &b[i + 8..(i + 8 + sz).min(b.len())];
        if id == b"fmt " {
            fmt = u16::from_le_bytes(body[0..2].try_into().unwrap());
            bits = u16::from_le_bytes(body[14..16].try_into().unwrap());
        } else if id == b"data" {
            data = body;
            break;
        }
        i += 8 + sz + (sz & 1);
    }
    match (fmt, bits) {
        (3, 32) => data
            .chunks_exact(4)
            .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
            .collect(),
        (1, 16) => data
            .chunks_exact(2)
            .map(|c| i16::from_le_bytes(c.try_into().unwrap()) as f32 / 32768.0)
            .collect(),
        _ => panic!("{}: wav format {fmt} bits {bits}", path.display()),
    }
}

fn cpu_secs() -> f64 {
    #[cfg(unix)]
    {
        #[repr(C)]
        struct Timeval {
            sec: i64,
            usec: i64,
        }
        #[repr(C)]
        struct Rusage {
            utime: Timeval,
            stime: Timeval,
            rest: [i64; 14],
        }
        unsafe extern "C" {
            fn getrusage(who: i32, usage: *mut Rusage) -> i32;
        }
        let mut u = Rusage {
            utime: Timeval { sec: 0, usec: 0 },
            stime: Timeval { sec: 0, usec: 0 },
            rest: [0; 14],
        };
        // SAFETY: getrusage writes a Rusage for this process (RUSAGE_SELF = 0).
        let ok = unsafe { getrusage(0, &mut u) };
        assert_eq!(ok, 0);
        (u.utime.sec + u.stime.sec) as f64 + (u.utime.usec + u.stime.usec) as f64 / 1e6
    }
    #[cfg(not(unix))]
    {
        0.0
    }
}
