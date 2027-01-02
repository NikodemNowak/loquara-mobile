//! Speed and texts of a build, for the ARM workflow.
//!
//! arm download <models> <pack>..
//! arm time <models> <fleurs> <threads> <live|whole> <lang> <n>     one line: wall, processor time, seconds of speech
//! arm texts <models> <fleurs> <threads> <lang> <n> <skip>          live and whole text of every recording
//! arm profile <models> <fleurs> <threads> <live|whole> <lang> <n>  (feature tinyasr/prof)
//! arm clock                                                        cycles per ns, from a chain of additions

#![allow(clippy::all, clippy::restriction, clippy::pedantic, unsafe_code)]

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use loquara_core::recognizer::Recognizer;
use loquara_core::stream::Stream;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let a: Vec<&str> = args.iter().map(String::as_str).collect();
    match a[..] {
        ["download", models, ref packs @ ..] => {
            std::fs::create_dir_all(models).unwrap();
            for p in packs {
                loquara_core::store::download(Path::new(models), p, |_, _| true).unwrap();
            }
        }
        ["clock"] => println!("clock {:.3}", clock()),
        [what @ ("time" | "profile"), models, fleurs, threads, mode, lang, n] => {
            let clips = clips(fleurs, lang, n.parse().unwrap(), 0);
            let rec = recognizer(models, threads, lang);
            run(&rec, &clips[0].1, mode, lang);
            #[cfg(prof)]
            (tinyasr::prof::take(), tinyasr::prof::shapes());
            let (t, c) = (Instant::now(), cpu());
            for (_, s) in &clips {
                run(&rec, s, mode, lang);
            }
            let (wall, cpu) = (t.elapsed().as_secs_f64(), cpu() - c);
            let audio: usize = clips.iter().map(|c| c.1.len()).sum();
            println!("time wall={wall:.4} cpu={cpu:.4} audio={:.2} clock={:.3} peak={:.1}", audio as f64 / 16e3, clock(), peak());
            #[cfg(prof)]
            if what == "profile" {
                profile(wall);
            }
            let _ = what;
        }
        ["texts", models, fleurs, threads, lang, n, skip] => {
            let rec = recognizer(models, threads, lang);
            for (id, s) in clips(fleurs, lang, n.parse().unwrap(), skip.parse().unwrap()) {
                println!("{id}\tlive\t{}", run(&rec, &s, "live", lang));
                println!("{id}\twhole\t{}", run(&rec, &s, "whole", lang));
            }
        }
        #[cfg(prof)]
        ["products", rounds] => {
            let c = clock();
            for (what, v) in tinyasr::prof::products(rounds.parse().unwrap()) {
                println!("{what:40} {v:8.1} /ns {:7.1} /cycle", v / c);
            }
        }
        _ => panic!("see the top of arm.rs"),
    }
}

#[cfg(prof)]
fn profile(wall: f64) {
    let c = clock();
    println!("{:45} {:>9} {:>6} {:>9}", "stage", "own ms", "%", "calls");
    for (name, _, own, n, _) in tinyasr::prof::take() {
        println!("{name:45} {:9.1} {:6.1} {n:9}", own as f64 / 1e6, own as f64 / 1e7 / wall);
    }
    let bucket = |m: usize| if m <= 4 { m } else { m.next_power_of_two() };
    let mut sum = std::collections::BTreeMap::new();
    let mut by_rows = std::collections::BTreeMap::new();
    for ((kind, m, k, n, g), (calls, ns)) in tinyasr::prof::shapes() {
        for (map, key) in [(&mut sum, (kind, k, n, g, bucket(m))), (&mut by_rows, (kind, 0, 0, 0, bucket(m)))] {
            let e: &mut (u64, u64, u64) = map.entry(key).or_default();
            *e = (e.0 + calls, e.1 + ns, e.2 + calls * (m * n * k) as u64);
        }
    }
    for (title, map, min) in [("by rows", by_rows, 0.0), ("by shape", sum, 0.5)] {
        println!("-- {title}: rows<=, MAC per cycle");
        let mut v: Vec<_> = map.into_iter().collect();
        v.sort_by_key(|x| std::cmp::Reverse(x.1.1));
        for ((kind, k, n, g, m), (calls, ns, macs)) in v {
            let part = ns as f64 / 1e7 / wall;
            if part >= min {
                println!("{kind:10} k {k:5} n {n:5} g {g:4} m<={m:5} calls {calls:7} ms {:8.1} {part:5.1}% Gmac {:7.3} mac/ns {:6.1} mac/cycle {:6.1}", ns as f64 / 1e6, macs as f64 / 1e9, macs as f64 / ns as f64, macs as f64 / ns as f64 / c);
            }
        }
    }
}

fn recognizer(models: &str, threads: &str, lang: &str) -> Arc<Mutex<Recognizer>> {
    let mut r = Recognizer::new(PathBuf::from(models), threads.parse().unwrap());
    r.preload(&[lang]).unwrap();
    Arc::new(Mutex::new(r))
}

fn run(rec: &Arc<Mutex<Recognizer>>, samples: &[f32], mode: &str, lang: &str) -> String {
    let t = if mode == "live" {
        let mut s = Stream::start(rec.clone(), &[lang], &[]).unwrap();
        for p in samples.chunks(1600) {
            s.push(p).unwrap();
        }
        s.finish().unwrap()
    } else {
        rec.lock().unwrap().transcribe(samples, &[lang], &[]).unwrap()
    };
    t.text.replace(['\t', '\n'], " ")
}

fn clips(fleurs: &str, lang: &str, n: usize, skip: usize) -> Vec<(String, Vec<f32>)> {
    let folder = ["pl_pl", "en_us", "de_de", "ar_eg"].into_iter().find(|f| f.starts_with(lang)).unwrap();
    let root = Path::new(fleurs).join(folder);
    let tsv = std::fs::read_to_string(root.join("test.tsv")).unwrap();
    let mut seen = std::collections::BTreeSet::new();
    tsv.lines()
        .filter_map(|l| l.split('\t').nth(1))
        .filter(|f| seen.insert(f.to_string()))
        .skip(skip)
        .filter_map(|f| Some((f.trim_end_matches(".wav").to_string(), wav(&root.join("test").join(f))?)))
        .take(n)
        .collect()
}

fn wav(path: &Path) -> Option<Vec<f32>> {
    let b = std::fs::read(path).ok()?;
    let (mut i, mut float) = (12, false);
    loop {
        let size = u32::from_le_bytes(b[i + 4..i + 8].try_into().unwrap()) as usize;
        let body = &b[i + 8..(i + 8 + size).min(b.len())];
        match &b[i..i + 4] {
            b"fmt " => float = body[0] == 3,
            b"data" if float => return Some(body.chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap())).collect()),
            b"data" => return Some(body.chunks_exact(2).map(|c| i16::from_le_bytes(c.try_into().unwrap()) as f32 / 32768.0).collect()),
            _ => {}
        }
        i += 8 + size + (size & 1);
    }
}

/// Cycles per ns: dependent additions, one a cycle.
fn clock() -> f64 {
    let mut best = 0f64;
    for _ in 0..40 {
        let t = Instant::now();
        let mut x = 1u64;
        for _ in 0..20_000 {
            #[cfg(target_arch = "aarch64")]
            unsafe {
                std::arch::asm!("add {x}, {x}, #1", "add {x}, {x}, #3", "add {x}, {x}, #1", "add {x}, {x}, #3", "add {x}, {x}, #1", "add {x}, {x}, #3", "add {x}, {x}, #1", "add {x}, {x}, #3", x = inout(reg) x)
            };
            #[cfg(target_arch = "x86_64")]
            unsafe {
                std::arch::asm!("lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", "lea {x}, [{x} + {x}]", x = inout(reg) x)
            };
        }
        std::hint::black_box(x);
        best = best.max(160_000.0 / t.elapsed().as_nanos() as f64);
    }
    best
}

#[cfg(unix)]
fn usage() -> [i64; 18] {
    unsafe extern "C" {
        fn getrusage(who: i32, usage: *mut i64) -> i32;
    }
    let mut u = [0i64; 18];
    assert_eq!(unsafe { getrusage(0, u.as_mut_ptr()) }, 0);
    u
}

/// Processor time, s.
fn cpu() -> f64 {
    #[cfg(unix)]
    {
        let u = usage();
        // the microseconds are 32 bits on Apple
        return (u[0] + u[2]) as f64 + ((u[1] as i32) as f64 + (u[3] as i32) as f64) / 1e6;
    }
    #[cfg(not(unix))]
    0.0
}

/// The largest resident size, MB.
fn peak() -> f64 {
    #[cfg(unix)]
    return usage()[4] as f64 / if cfg!(target_vendor = "apple") { 1e6 } else { 1e3 };
    #[cfg(not(unix))]
    0.0
}
