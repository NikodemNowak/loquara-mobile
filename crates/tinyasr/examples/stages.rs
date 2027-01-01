//! stages <model.tzf> <silero_vad.onnx> <16 kHz mono 16-bit .wav> <language> <threads>: where the time of a live dictation goes.
//! With no arguments: the speed of the matrix products and the peak of the integer multiply-add instruction.
use std::time::Instant;
use tinyasr::{Models, Options, Session, prof};

#[cfg(target_arch = "aarch64")]
#[target_feature(enable = "dotprod")]
fn peak() -> f64 {
    let mut best = f64::MAX;
    for _ in 0..50 {
        let n = 200_000u64;
        let t = Instant::now();
        unsafe {
            core::arch::asm!("2:",
                "sdot v0.4s, v30.16b, v31.16b", "sdot v1.4s, v30.16b, v31.16b", "sdot v2.4s, v30.16b, v31.16b", "sdot v3.4s, v30.16b, v31.16b",
                "sdot v4.4s, v30.16b, v31.16b", "sdot v5.4s, v30.16b, v31.16b", "sdot v6.4s, v30.16b, v31.16b", "sdot v7.4s, v30.16b, v31.16b",
                "sdot v16.4s, v30.16b, v31.16b", "sdot v17.4s, v30.16b, v31.16b", "sdot v18.4s, v30.16b, v31.16b", "sdot v19.4s, v30.16b, v31.16b",
                "sdot v20.4s, v30.16b, v31.16b", "sdot v21.4s, v30.16b, v31.16b", "sdot v22.4s, v30.16b, v31.16b", "sdot v23.4s, v30.16b, v31.16b",
                "subs {n}, {n}, #1", "b.ne 2b", n = inout(reg) n => _,
                out("v0") _, out("v1") _, out("v2") _, out("v3") _, out("v4") _, out("v5") _, out("v6") _, out("v7") _,
                out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _, out("v22") _, out("v23") _, options(nostack));
        }
        best = best.min(t.elapsed().as_nanos() as f64);
    }
    200_000.0 * 256.0 / best
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [model, vad, wav, lang, threads] = &args[..] else {
        #[cfg(target_arch = "aarch64")]
        println!("peak of sdot: {:.0} multiply-adds per ns", unsafe { peak() });
        for (what, speed) in prof::products(30) {
            println!("{speed:7.1}  {what}");
        }
        return;
    };
    let sound: Vec<f32> = std::fs::read(wav).unwrap()[44..].chunks_exact(2).map(|b| f32::from(i16::from_le_bytes([b[0], b[1]])) / 32768.0).collect();
    let mut models = Models::load_file(model, vad).unwrap();
    models.set_threads(threads.parse().unwrap());
    let mut best = (f64::MAX, Vec::new());
    for _ in 0..12 {
        prof::take();
        let t = Instant::now();
        let mut s = Session::new(&models, lang, Options { clock: Some(Box::new(|| 0.0)), ..Default::default() }).unwrap();
        for part in sound.chunks(1600) {
            s.push(part);
        }
        s.finish();
        let ms = t.elapsed().as_secs_f64() * 1e3;
        if ms < best.0 {
            best = (ms, prof::take());
        }
    }
    println!("{lang}, {threads} threads: {:.0} ms", best.0);
    let all: u64 = best.1.iter().map(|r| r.2).sum();
    for (name, _, own, times, alone) in &best.1 {
        println!("{:5.1}% {:8.1} ms {:7}x  alone {:7.1} ms  {name}", *own as f64 * 100.0 / all as f64, *own as f64 / 1e6, times, *alone as f64 / 1e6);
    }
}
