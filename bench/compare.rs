//! Recognizes one recording again and again and prints what it cost, to compare two revisions of the engine: build this
//! file against both and run them in turns (`.github/workflows/arm.yml` does).
//!
//! compare <live|full> <model.tzf> <silero_vad.onnx> <16 kHz mono 16-bit .wav> <language> <threads> <passes>
//!
//! First `load\t<cpu ms>\t<wall ms>`, the time to load the models, then one line per pass:
//! `<cpu ms>\t<wall ms>\t<M cycles>\t<M instructions>\t<text>` (cycles and instructions on macOS, else 0).
//!
//! `live` hands over 100 ms at a time as fast as it is taken. The session's clock stands still, so every pass
//! re-decodes at the same places, however fast the machine is.

use tinyasr::{DEFAULT_BEAM, Event, Models, Options, Session, Transcription, Word};

#[cfg(unix)]
fn cpu_ms() -> f64 {
    #[repr(C)]
    struct Timespec {
        s: core::ffi::c_long,
        ns: core::ffi::c_long,
    }
    unsafe extern "C" {
        fn clock_gettime(id: i32, t: *mut Timespec) -> i32;
    }
    const PROCESS_CPU: i32 = if cfg!(target_vendor = "apple") { 12 } else { 2 };
    let mut t = Timespec { s: 0, ns: 0 };
    // SAFETY: t is a timespec of a 64-bit system.
    unsafe { clock_gettime(PROCESS_CPU, &mut t) };
    t.s as f64 * 1e3 + t.ns as f64 / 1e6
}

#[cfg(not(unix))]
fn cpu_ms() -> f64 {
    0.0
}

/// (cycles, instructions) of this process so far.
#[cfg(target_os = "macos")]
fn counters() -> (u64, u64) {
    unsafe extern "C" {
        fn proc_pid_rusage(pid: i32, flavor: i32, buf: *mut u64) -> i32;
    }
    // rusage_info_v4 (<sys/resource.h>): a 16-byte uuid, then u64 fields; ri_instructions is the 30th, ri_cycles the 31st
    let mut b = [0u64; 64];
    // SAFETY: the buffer is larger than rusage_info_v4 (296 bytes).
    let r = unsafe { proc_pid_rusage(std::process::id() as i32, 4, b.as_mut_ptr()) };
    if r == 0 { (b[2 + 30], b[2 + 29]) } else { (0, 0) }
}

#[cfg(not(target_os = "macos"))]
fn counters() -> (u64, u64) {
    (0, 0)
}

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let [mode, model, vad, wav, lang, threads, passes] = &a[..] else {
        eprintln!("compare <live|full> <model.tzf> <silero_vad.onnx> <16 kHz mono 16-bit .wav> <language> <threads> <passes>");
        std::process::exit(2);
    };
    let audio: Vec<f32> = std::fs::read(wav).expect("wav")[44..].chunks_exact(2).map(|b| f32::from(i16::from_le_bytes([b[0], b[1]])) / 32768.0).collect();
    let (c0, t0) = (cpu_ms(), std::time::Instant::now());
    let mut models = Models::load_file(model, vad).expect("model");
    println!("load\t{:.2}\t{:.2}", cpu_ms() - c0, t0.elapsed().as_secs_f64() * 1e3);
    models.set_threads(threads.parse().expect("threads"));
    for _ in 0..passes.parse::<usize>().expect("passes") {
        let (c0, k0, t0) = (cpu_ms(), counters(), std::time::Instant::now());
        let mut words: Vec<Word> = Vec::new();
        let mut shown = 0u64; // a hash of everything a live session reported, in order
        if mode == "live" {
            let mut s = Session::new(&models, lang, Options { clock: Some(Box::new(|| 0.0)), ..Default::default() }).expect("session");
            let mut take = |events: Vec<Event>| {
                for e in events {
                    format!("{e:?}").bytes().for_each(|b| shown = (shown ^ u64::from(b)).wrapping_mul(0x100_0000_01b3));
                    if let Event::Commit(w) = e {
                        words.extend(w);
                    }
                }
            };
            audio.chunks(1600).for_each(|x| take(s.push(x)));
            take(s.finish());
        } else {
            let mut t = Transcription::new(&models, lang, DEFAULT_BEAM).expect("transcription");
            t.push(&audio);
            t.finish();
            words.extend(t.by_ref().flatten());
        }
        let (c1, k1) = (cpu_ms(), counters());
        let text: Vec<String> = words.iter().map(|w| w.text.clone()).collect();
        println!("{:.2}\t{:.2}\t{:.1}\t{:.1}\t{}", c1 - c0, t0.elapsed().as_secs_f64() * 1e3, (k1.0 - k0.0) as f64 / 1e6, (k1.1 - k0.1) as f64 / 1e6, text.join(" "));
        if std::env::var_os("SHOWN").is_some() {
            println!("shown {shown:016x}");
        }
    }
}
