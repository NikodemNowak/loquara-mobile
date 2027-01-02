//! Whether to multiply on the matrix unit (SME2) of Apple's M4, A18 and later: only after a check in this very process that
//! it gives the same bits as `sdot` and is clearly faster, and only if the host remembers a check that did not end.
//! Until then, and without a call of [`choose_kernel`], everything runs on `sdot`.

#[cfg(target_arch = "aarch64")]
use crate::kernels::{Block, Quant, sme};
use std::sync::Mutex;

/// What the host does around the check of a kernel that may end the process (an instruction the system refuses) or never
/// return. The library keeps nothing itself: the host stores a mark, in a file for example.
pub trait KernelTrial {
    /// The kernel is about to run for the first time. If a mark from an earlier `begin` is still there, that check never
    /// ended: return false and keep the mark (the kernel is then not tried). Else store a mark, durably, and return true;
    /// false also when it cannot be stored.
    fn begin(&mut self) -> bool;
    /// The check ended, whatever its result: remove the mark. Not called when it hangs.
    fn end(&mut self);
}

/// Which kernel multiplies, and why. `Display` gives one line for a log.
#[derive(Clone, Debug, PartialEq)]
pub struct KernelReport {
    /// "sme2", "sdot", "i8mm", "neon", ...
    pub kernel: &'static str,
    pub why: &'static str,
    /// What the system says about the processor.
    pub system: String,
    /// The threads the check ran on; 0 when nothing was measured.
    pub threads: usize,
    /// The medians for each size measured: (rows, sdot, SME2), in microseconds.
    pub times: Vec<(usize, f64, f64)>,
    /// How long the whole check took, in microseconds.
    pub took: f64,
}

impl core::fmt::Display for KernelReport {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        write!(f, "tinyasr kernel: {} ({}); {}", self.kernel, self.why, self.system)?;
        if self.threads > 0 {
            let sum = |i: fn(&(usize, f64, f64)) -> f64| self.times.iter().map(i).sum::<f64>();
            write!(f, "; {} threads, sdot {:.0} us, sme2 {:.0} us (", self.threads, sum(|t| t.1), sum(|t| t.2))?;
            for (i, (rows, a, b)) in self.times.iter().enumerate() {
                write!(f, "{}{rows} rows {a:.0}/{b:.0}", if i > 0 { ", " } else { "" })?;
            }
            write!(f, "); check {:.1} ms", self.took / 1e3)?;
        }
        Ok(())
    }
}

/// Chooses the kernel, once per process (later calls return the first one's report). Where the system offers SME2 to
/// programs this runs a check of a few milliseconds on `threads` threads (as in [`crate::Models::set_threads`]).
///
/// Call it on the thread that recognizes, or one of the same priority, when nobody waits: after loading a model, not when
/// a recording starts. Recognition may already run; it uses `sdot` until the choice is made, with the same results.
/// TINYASR_KERNEL=sdot in the environment keeps SME2 off, and no check runs.
pub fn choose_kernel(threads: usize, trial: &mut dyn KernelTrial) -> KernelReport {
    static DONE: Mutex<Option<KernelReport>> = Mutex::new(None);
    let mut done = DONE.lock().unwrap_or_else(|e| e.into_inner());
    done.get_or_insert_with(|| choose(threads.max(1), trial)).clone()
}

#[cfg(not(target_arch = "aarch64"))]
fn choose(threads: usize, _: &mut dyn KernelTrial) -> KernelReport {
    #[cfg(target_arch = "x86_64")]
    {
        return choose_x86(threads);
    }
    #[cfg(not(target_arch = "x86_64"))]
    plain("the processor's features")
}

/// On x86-64 without AVX the integer kernel is SSSE3 (same bits as the AVX one). Cap with TINYASR_X86=sse2 to
/// simulate the old f32 path, or TINYASR_X86=ssse3 on a machine that has AVX.
#[cfg(target_arch = "x86_64")]
fn choose_x86(_: usize) -> KernelReport {
    if crate::kernels::x86() == crate::kernels::X86::Ssse3 {
        let mut r = plain("SSSE3, no AVX");
        r.kernel = "ssse3";
        r
    } else {
        plain("the processor's features")
    }
}

fn plain(why: &'static str) -> KernelReport {
    #[cfg(target_arch = "aarch64")]
    let system = sme::system();
    #[cfg(not(target_arch = "aarch64"))]
    let system = String::from(std::env::consts::ARCH);
    KernelReport { kernel: crate::kernels::path().name(), why, system, threads: 0, times: Vec::new(), took: 0.0 }
}

#[cfg(target_arch = "aarch64")]
fn choose(threads: usize, trial: &mut dyn KernelTrial) -> KernelReport {
    if std::env::var_os("TINYASR_KERNEL").is_some() || std::env::var_os("INT8_DOT").is_some() {
        let r = plain("asked for in the environment");
        return if sme::on() { KernelReport { kernel: "sme2", ..r } } else { r };
    }
    if crate::kernels::path() != crate::kernels::Path::Dot {
        return plain("the processor's features");
    }
    if !sme::usable() {
        return plain("no SME2 for programs here");
    }
    let r = consider(threads, trial, Block::Sdot, Block::Sme2, PATIENCE);
    if r.kernel == "sme2" {
        sme::turn_on();
    }
    r
}

/// How long to wait for the check, in slices of `SLICE`: a program put to sleep meanwhile loses one of them, not all.
#[cfg(target_arch = "aarch64")]
const PATIENCE: u32 = 100;
#[cfg(target_arch = "aarch64")]
const SLICE: std::time::Duration = std::time::Duration::from_millis(20);

/// Tries `new` against `old` on a thread of its own.
#[cfg(target_arch = "aarch64")]
fn consider(threads: usize, trial: &mut dyn KernelTrial, old: Block, new: Block, patience: u32) -> KernelReport {
    use std::sync::mpsc::{RecvTimeoutError, channel};
    if !trial.begin() {
        return plain("an earlier check of SME2 did not end");
    }
    let t = std::time::Instant::now();
    let (tx, rx) = channel();
    let qos = crate::cores::qos();
    let run = move || {
        crate::cores::set_qos(qos);
        // a win counts only when it repeats: a busy moment can favour either
        let twice = check(threads, old, new).map(|r| judge(&r)).and_then(|first| if first.0 { check(threads, old, new).map(|r| judge(&r)) } else { Some(first) });
        let _ = tx.send(twice);
    };
    if std::thread::Builder::new().name("tinyasr-check".into()).spawn(run).is_err() {
        trial.end();
        return plain("no thread for the check of SME2");
    }
    let mut result = Err(RecvTimeoutError::Timeout);
    for _ in 0..patience {
        result = rx.recv_timeout(SLICE);
        if !matches!(result, Err(RecvTimeoutError::Timeout)) {
            break;
        }
    }
    let result = match result {
        // the thread cannot be stopped; the mark stays, so the next process does not start another one
        Err(RecvTimeoutError::Timeout) => return plain("the check of SME2 hangs"),
        Err(RecvTimeoutError::Disconnected) => None,
        Ok(r) => Some(r),
    };
    trial.end();
    let Some(result) = result else {
        return plain("the check of SME2 failed");
    };
    let Some((faster, times)) = result else {
        return plain("SME2 gives other results than sdot");
    };
    let (kernel, why) = if faster { ("sme2", "same results as sdot, clearly faster") } else { ("sdot", "SME2 is not clearly faster") };
    KernelReport { kernel, why, threads, times: ROWS.iter().zip(times).map(|(&r, (a, b))| (r, a, b)).collect(), took: t.elapsed().as_secs_f64() * 1e6, ..plain("") }
}

/// Rows of the products timed: a live step, short and long open sentences.
#[cfg(target_arch = "aarch64")]
const ROWS: [usize; 3] = [16, 48, 128];
#[cfg(target_arch = "aarch64")]
const ROUNDS: usize = 5;

/// One round: the time of each size, in microseconds, on the old and the new kernel.
#[cfg(target_arch = "aarch64")]
type Round = [(f64, f64); ROWS.len()];

/// Whether the new kernel clearly wins, and the medians. It must take at least 15% less time in all, by the medians and by
/// the best times (which other programs disturb least), be ahead in all rounds but one, and lose no size by more than 10%.
#[cfg(target_arch = "aarch64")]
fn judge(rounds: &[Round; ROUNDS]) -> (bool, [(f64, f64); ROWS.len()]) {
    // the time of each size at a place among the sorted rounds: 0 the best
    let at = |place: usize| -> [(f64, f64); ROWS.len()] {
        let pick = |mut v: [f64; ROUNDS]| {
            v.sort_by(f64::total_cmp);
            v[place]
        };
        core::array::from_fn(|i| (pick(rounds.map(|r| r[i].0)), pick(rounds.map(|r| r[i].1))))
    };
    let sum = |t: &Round| t.iter().fold((0.0, 0.0), |s, x| (s.0 + x.0, s.1 + x.1));
    let (best, times) = (at(0), at(ROUNDS / 2));
    let less = [best, times].iter().map(sum).all(|(old, new)| new <= 0.85 * old);
    let ahead = rounds.iter().map(sum).filter(|(a, b)| b < a).count();
    (less && ahead + 1 >= ROUNDS && times.iter().all(|(a, b)| *b <= 1.1 * a), times)
}

/// Runs both kernels on the same data. None: a result differs, in whatever bit.
#[cfg(target_arch = "aarch64")]
fn check(threads: usize, old: Block, new: Block) -> Option<[Round; ROUNDS]> {
    use crate::kernels::{Lay, pack_rows};
    let mut seed = 7u32;
    let mut rnd = move || {
        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        seed >> 16
    };
    let same = |x: &[f32], y: &[f32]| x.iter().zip(y).all(|(x, y)| x.to_bits() == y.to_bits());
    // every shape of block the kernel treats differently, narrow and odd edges, on ordinary and on extreme values
    for (n, k, g) in [(16usize, 16usize, 16usize), (24, 64, 64), (61, 192, 64), (40, 128, 32)] {
        for int4 in [true, false] {
            // the largest codes of both signs; scales whose products are tiny (also subnormal), ordinary and huge
            for (extreme, size) in [(false, 1.0), (true, 1.0), (false, 1e-21), (true, 1e15)] {
                let raw: Vec<u8> = (0..n * k / if int4 { 2 } else { 1 }).map(|_| if extreme { [0x00, 0xff, 0x80, 0x7f, 0x08][rnd() as usize % 5] } else { rnd() as u8 }).collect();
                let scale: Vec<f32> = (0..n * k / g).map(|_| (rnd() as f32 / 65536.0 - 0.3) * 0.01 * size).collect();
                let bias: Vec<f32> = (0..n.next_multiple_of(8)).map(|_| (rnd() as f32 / 32768.0 - 1.0) * size).collect();
                let m = Quant::from_file_as(n, k, g, int4, Lay::Dot4, &raw, &scale);
                for rows in [15, 16, 33, 48] {
                    let a: Vec<f32> = (0..rows * k).map(|_| if extreme { [-3.0, 3.0, 0.0][rnd() as usize % 3] } else { rnd() as f32 / 1e4 - 3.3 } * size).collect();
                    let (q, sa) = pack_rows(&a, rows, k, g);
                    let (mut x, mut y) = (vec![0f32; rows * n], vec![0f32; rows * n]);
                    m.block4(old, &q, &sa, rows, 0, n.div_ceil(8), &bias, &mut x, 0, n);
                    m.block4(new, &q, &sa, rows, 0, n.div_ceil(8), &bias, &mut y, 0, n);
                    if !same(&x, &y) {
                        return None;
                    }
                }
            }
        }
    }
    // whole products of the size of the model's, on as many threads as it uses
    let (n, k, g) = (768, 512, 64);
    let raw: Vec<u8> = (0..n * k / 2).map(|_| rnd() as u8).collect();
    let scale: Vec<f32> = (0..n * k / g).map(|_| rnd() as f32 / 9e6).collect();
    let m = Quant::from_file_as(n, k, g, true, Lay::Dot4, &raw, &scale);
    let a: Vec<f32> = (0..ROWS[ROWS.len() - 1] * k).map(|_| rnd() as f32 / 1e4 - 3.3).collect();
    let exec = (threads > 1).then(|| std::sync::Arc::new(crate::par::Exec::Pool(crate::par::Pool::new(threads))));
    crate::par::enter(exec.as_ref(), || {
        let mut rounds = [Round::default(); ROUNDS];
        for r in 0..=ROUNDS {
            let mut round = Round::default();
            for (time, &rows) in round.iter_mut().zip(&ROWS) {
                let run = |block| {
                    let t = std::time::Instant::now();
                    let out = m.gemm4_on(block, &a[..rows * k], rows, None, false);
                    (t.elapsed().as_secs_f64() * 1e6, out)
                };
                // in turns, so that a change of the clock meets both
                let ((t0, x), (t1, y)) = if r % 2 == 0 {
                    let x = run(old);
                    (x, run(new))
                } else {
                    let y = run(new);
                    (run(old), y)
                };
                if !same(&x, &y) {
                    return None;
                }
                *time = (t0, t1);
            }
            // the first round only warms up
            if r > 0 {
                rounds[r - 1] = round;
            }
        }
        Some(rounds)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Keeps the mark in memory.
    #[derive(Default)]
    struct Memory {
        mark: bool,
        calls: Vec<&'static str>,
    }

    impl KernelTrial for Memory {
        fn begin(&mut self) -> bool {
            self.calls.push("begin");
            !core::mem::replace(&mut self.mark, true)
        }
        fn end(&mut self) {
            self.calls.push("end");
            self.mark = false;
        }
    }

    #[test]
    fn chosen_once() {
        let mut t = Memory::default();
        let r = choose_kernel(2, &mut t);
        std::println!("{r}");
        assert!(!t.mark);
        let n = t.calls.len();
        assert_eq!(choose_kernel(1, &mut t), r);
        assert_eq!(t.calls.len(), n);
        if !cfg!(target_vendor = "apple") && std::env::var_os("TINYASR_KERNEL").is_none() {
            assert!(r.kernel != "sme2");
        }
    }

    #[cfg(target_arch = "aarch64")]
    mod kernel {
        use super::*;
        use crate::kernels::Fault;

        // the emulator is hundreds of times slower than a processor
        const LONG: u32 = 100_000;

        fn dot() -> bool {
            std::arch::is_aarch64_feature_detected!("dotprod")
        }

        #[test]
        fn wins_only_clearly() {
            let r = |a: f64, b: f64| [(a, b); ROWS.len()];
            assert!(judge(&[r(100.0, 50.0); ROUNDS]).0);
            assert!(!judge(&[r(100.0, 90.0); ROUNDS]).0);
            assert!(!judge(&[r(100.0, 200.0); ROUNDS]).0);
            // ahead in the median but not steadily
            assert!(!judge(&[r(100.0, 50.0), r(100.0, 50.0), r(100.0, 50.0), r(50.0, 100.0), r(50.0, 100.0)]).0);
            // only a disturbance made it look slower: the best times are the same
            assert!(!judge(&[r(100.0, 99.0), r(200.0, 101.0), r(200.0, 101.0), r(200.0, 101.0), r(200.0, 101.0)]).0);
            // one size gets slower
            assert!(!judge(&[[(100.0, 150.0), (100.0, 20.0), (300.0, 60.0)]; ROUNDS]).0);
        }

        #[test]
        fn faults_keep_sdot() {
            if !dot() {
                return;
            }
            for (fault, why) in [(Fault::Wrong, "SME2 gives other results than sdot"), (Fault::WrongOnThreads, "SME2 gives other results than sdot"), (Fault::Slow, "SME2 is not clearly faster"), (Fault::Panic, "the check of SME2 failed")] {
                let mut t = Memory::default();
                let r = consider(2, &mut t, Block::Sdot, Block::Fake(fault), LONG);
                assert_eq!((r.kernel != "sme2", r.why), (true, why), "{r}");
                assert_eq!((t.mark, t.calls), (false, vec!["begin", "end"]));
            }
            // a clear winner is taken
            let mut t = Memory::default();
            let r = consider(2, &mut t, Block::Fake(Fault::Slow), Block::Sdot, LONG);
            assert_eq!((r.kernel, r.threads, r.times.len()), ("sme2", 2, ROWS.len()), "{r}");
            assert!(!t.mark);
        }

        /// How long the check takes on a real processor: `sdot` against itself.
        #[test]
        fn check_is_short() {
            if !dot() {
                return;
            }
            for threads in [1, 2, 4] {
                let r = consider(threads, &mut Memory::default(), Block::Sdot, Block::Sdot, LONG);
                std::println!("sdot twice: {r}");
                assert_eq!(r.threads, threads);
            }
        }

        /// How often noise makes a kernel win against itself, on one check and on two in a row.
        #[test]
        #[ignore = "a measurement"]
        fn false_wins() {
            for threads in [1, 2, 4] {
                let won: Vec<bool> = (0..300).map(|_| judge(&check(threads, Block::Sdot, Block::Sdot).unwrap()).0).collect();
                let twice = won.chunks(2).filter(|w| w.iter().all(|w| *w)).count();
                std::println!("{threads} threads: {} of {} checks, {twice} of {} pairs", won.iter().filter(|w| **w).count(), won.len(), won.len() / 2);
            }
        }

        #[test]
        fn a_hang_is_remembered() {
            if !dot() {
                return;
            }
            let mut t = Memory::default();
            let r = consider(1, &mut t, Block::Sdot, Block::Fake(Fault::Hang), 5);
            assert_eq!((r.why, t.mark), ("the check of SME2 hangs", true));
            // the next start finds the mark
            let r = consider(1, &mut t, Block::Sdot, Block::Fake(Fault::Wrong), 5);
            assert_eq!((r.why, t.mark), ("an earlier check of SME2 did not end", true));
            assert_eq!(t.calls, ["begin", "begin"]);
        }

        /// An illegal instruction ends a process of its own; the file it leaves keeps the next one from trying.
        #[test]
        fn a_crash_is_remembered() {
            struct File(std::path::PathBuf);
            impl KernelTrial for File {
                fn begin(&mut self) -> bool {
                    std::fs::OpenOptions::new().write(true).create_new(true).open(&self.0).is_ok_and(|f| f.sync_all().is_ok())
                }
                fn end(&mut self) {
                    let _ = std::fs::remove_file(&self.0);
                }
            }
            if !dot() {
                return;
            }
            const VAR: &str = "TINYASR_TEST_MARK";
            if let Some(p) = std::env::var_os(VAR) {
                consider(1, &mut File(p.into()), Block::Sdot, Block::Fake(Fault::Illegal), LONG);
                return;
            }
            let mut file = File(std::env::temp_dir().join(std::format!("tinyasr-mark-{}", std::process::id())));
            let out = std::process::Command::new(std::env::current_exe().unwrap()).args(["--exact", "choose::tests::kernel::a_crash_is_remembered"]).env(VAR, &file.0).output().unwrap();
            assert!(out.status.code().is_none(), "ended by a signal: {}", out.status);
            assert!(file.0.exists());
            assert_eq!(consider(1, &mut file, Block::Sdot, Block::Fake(Fault::Wrong), LONG).why, "an earlier check of SME2 did not end");
            assert!(file.0.exists());
            file.end();
            assert_eq!(consider(1, &mut file, Block::Sdot, Block::Fake(Fault::Wrong), LONG).why, "SME2 gives other results than sdot");
            assert!(!file.0.exists());
        }

        /// The real kernel, where it can run: the same results, also on several threads.
        #[test]
        fn sme2_passes() {
            if !sme::usable() {
                std::println!("no SME2 for programs here: not checked");
                return;
            }
            for threads in [1, 2, 4] {
                assert!(check(threads, Block::Sdot, Block::Sme2).is_some());
                let r = consider(threads, &mut Memory::default(), Block::Sdot, Block::Sme2, LONG);
                std::println!("{r}");
                assert_eq!(r.threads, threads);
            }
        }
    }
}
