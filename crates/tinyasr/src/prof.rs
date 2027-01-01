//! Times per stage (cargo feature `prof`, for `examples/stages.rs`; without it `prof!` is nothing at all). A stage is a
//! scope: its total includes the stages inside it, its own time does not. Every thread adds its own time.

#[cfg(feature = "prof")]
pub use imp::*;

/// `prof!("stage");` times the rest of the enclosing block.
macro_rules! prof {
    ($name:literal) => {
        #[cfg(feature = "prof")]
        let _stage = crate::prof::Stage::new($name);
    };
}
pub(crate) use prof;

#[cfg(feature = "prof")]
mod imp {
    use std::cell::{Cell, RefCell};
    use std::sync::Mutex;
    use std::time::Instant;

    /// (stage, total ns, own ns, times entered, own ns outside the tasks of a parallel step: nothing else ran then)
    pub type Row = (&'static str, u64, u64, u64, u64);

    static ROWS: Mutex<Vec<Row>> = Mutex::new(Vec::new());

    thread_local! {
        /// Time of the stages inside each open one.
        static OPEN: RefCell<Vec<u64>> = const { RefCell::new(Vec::new()) };
        static IN_TASK: Cell<bool> = const { Cell::new(false) };
    }

    /// One task of a parallel step.
    pub fn task(f: impl FnOnce()) {
        let before = IN_TASK.replace(true);
        {
            let _stage = Stage::new("tasks: rest");
            f();
        }
        IN_TASK.set(before);
    }

    pub struct Stage(&'static str, Instant);

    impl Stage {
        pub fn new(name: &'static str) -> Stage {
            OPEN.with(|o| o.borrow_mut().push(0));
            Stage(name, Instant::now())
        }
    }

    impl Drop for Stage {
        fn drop(&mut self) {
            let ns = self.1.elapsed().as_nanos() as u64;
            let inner = OPEN.with(|o| {
                let mut o = o.borrow_mut();
                let inner = o.pop().unwrap_or(0);
                if let Some(outer) = o.last_mut() {
                    *outer += ns;
                }
                inner
            });
            let own = ns.saturating_sub(inner);
            let alone = if IN_TASK.get() { 0 } else { own };
            let mut rows = ROWS.lock().unwrap_or_else(|e| e.into_inner());
            match rows.iter_mut().find(|r| r.0 == self.0) {
                Some(r) => (r.1, r.2, r.3, r.4) = (r.1 + ns, r.2 + own, r.3 + 1, r.4 + alone),
                None => rows.push((self.0, ns, own, 1, alone)),
            }
        }
    }

    /// The stages so far, the most own time first; starts over.
    pub fn take() -> Vec<Row> {
        let mut rows = core::mem::take(&mut *ROWS.lock().unwrap_or_else(|e| e.into_inner()));
        rows.sort_by_key(|r| core::cmp::Reverse(r.2));
        rows
    }
}

/// Speed of the matrix products, one thread: (what, multiply-adds per ns at best over `rounds`), for
/// `examples/stages.rs` with `only=products`.
#[cfg(feature = "prof")]
pub fn products(rounds: usize) -> Vec<(String, f64)> {
    use crate::kernels::{Linear, Packed, Quant, QuantF, Weight};
    let mut seed = 1u32;
    let mut code = move || {
        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (seed >> 24) as i8
    };
    let mut out = Vec::new();
    // (rows, outputs, inputs, group; 0: f32, 1: int8 x f32), int4: groups of 32 and 64 as in the models
    for (m, n, k, g) in [(400, 384, 1024, 64), (200, 512, 512, 64), (32, 1536, 512, 64), (10, 384, 384, 64), (1500, 384, 1536, 32), (4, 2048, 512, 512), (1, 2048, 512, 512), (200, 200, 32, 0), (4, 2000, 512, 1), (1, 2000, 512, 1), (100, 512, 2432, 1)] {
        let codes: Vec<i8> = (0..n * k).map(|_| code()).collect();
        let int4 = g == 64 || g == 32;
        let w = match g {
            0 => Weight::F32(Packed::from_rows(&codes.iter().map(|&c| c as f32).collect::<Vec<_>>(), n, k)),
            1 => Weight::I8(QuantF::new(n, k, |j, p| codes[j * k + p], |_| 0.01)),
            _ => Weight::Int(Quant::new(n, k, g, int4, |j, p| if int4 { codes[j * k + p] >> 4 } else { codes[j * k + p] }, |_, _| 0.01)),
        };
        let l = Linear { w, b: None };
        let a: Vec<f32> = (0..m * k).map(|_| code() as f32 / 100.0).collect();
        let reps = (4_000_000 / (m * n * k)).max(1);
        let mut best = f64::MAX;
        for _ in 0..rounds {
            let t = std::time::Instant::now();
            for _ in 0..reps {
                crate::pool::give(std::hint::black_box(l.apply(&a, m)));
            }
            best = best.min(t.elapsed().as_nanos() as f64 / reps as f64);
        }
        let kind = match g {
            0 => "f32".to_string(),
            1 => "int8 x f32".to_string(),
            _ => format!("int{} group {g}", if int4 { 4 } else { 8 }),
        };
        out.push((format!("{kind}: {m} x {k} by {n}"), (m * n * k) as f64 / best));
    }
    out
}
