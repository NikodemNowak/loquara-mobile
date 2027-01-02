// Adds the shape counters to a checkout (argument: repo root). Only for profile builds.
import { readFileSync, writeFileSync } from 'node:fs';
const root = process.argv[2] ?? '.', f = p => `${root}/crates/tinyasr/src/${p}`;
const edit = (p, list) => { let s = readFileSync(f(p), 'utf8'); for (const [a, b] of list) { if (!s.includes(a)) throw new Error(`${p}: ${a}`); s = s.replace(a, () => b); } writeFileSync(f(p), s); };
edit('prof.rs', [[`    /// The stages so far, the most own time first; starts over.`, `    /// (kind, rows, inputs, outputs, group) -> (calls, ns)
    pub type ShapeKey = (&'static str, usize, usize, usize, usize);
    static SHAPES: Mutex<std::collections::BTreeMap<ShapeKey, (u64, u64)>> = Mutex::new(std::collections::BTreeMap::new());

    pub struct Shape(ShapeKey, Instant);
    impl Shape {
        pub fn new(key: ShapeKey) -> Shape {
            Shape(key, Instant::now())
        }
    }
    impl Drop for Shape {
        fn drop(&mut self) {
            let ns = self.1.elapsed().as_nanos() as u64;
            let mut m = SHAPES.lock().unwrap_or_else(|e| e.into_inner());
            let e = m.entry(self.0).or_default();
            *e = (e.0 + 1, e.1 + ns);
        }
    }
    pub fn shapes() -> Vec<(ShapeKey, (u64, u64))> {
        core::mem::take(&mut *SHAPES.lock().unwrap_or_else(|e| e.into_inner())).into_iter().collect()
    }

    /// The stages so far, the most own time first; starts over.`]]);
edit('prof.rs', [[`        out.push((format!("{kind}: {m} x {k} by {n}"), (m * n * k) as f64 / best));
    }
`, `        out.push((format!("{kind}: {m} x {k} by {n}"), (m * n * k) as f64 / best));
    }
    // the same product with weights, activations and results that were not in the cache (64 MB of weights, by turns)
    for (m, n, k) in [(51, 384, 768), (51, 768, 384), (51, 1024, 384)] {
        let many = (64 << 20) / (n * k / 2);
        let ls: Vec<Linear> = (0..many).map(|_| Linear { w: Weight::Int(Quant::new(n, k, 64, true, |j, p| ((j * 31 + p * 17 + j * p) % 16) as i8 - 8, |_, _| 0.01)), b: None }).collect();
        let a: Vec<Vec<f32>> = (0..many / 4).map(|_| (0..m * k).map(|_| code() as f32 / 100.0).collect()).collect();
        for (what, one_l, one_a) in [("hot", true, true), ("weights cold", false, true), ("activations cold", true, false), ("both cold", false, false)] {
            let (mut best, mut sum) = (f64::MAX, 0.0);
            for _ in 0..rounds {
                let t = std::time::Instant::now();
                for i in 0..many {
                    let (l, a) = (&ls[if one_l { 0 } else { i }], &a[if one_a { 0 } else { i % a.len() }]);
                    crate::pool::give(std::hint::black_box(l.apply(a, m)));
                }
                let ns = t.elapsed().as_nanos() as f64 / many as f64;
                best = best.min(ns);
                sum += ns;
            }
            out.push((format!("{what}: {m} x {k} by {n}"), (m * n * k) as f64 / best));
            out.push((format!("{what}, mean: {m} x {k} by {n}"), (m * n * k) as f64 / (sum / rounds as f64)));
        }
    }
    // values per ns
    let x: Vec<f32> = (0..32 * 1024).map(|_| code() as f32 / 20.0).collect();
    let mut y = vec![0f32; x.len()];
    let fs: [(&str, &dyn Fn(&mut [f32])); 5] = [
        ("copy", &|_| ()),
        ("swoosh", &|y| y.chunks_exact_mut(1024).for_each(|y| crate::kernels::swoosh4(y, 4.0, 0.035))),
        ("sigmoid", &|y| y.chunks_exact_mut(1024).for_each(crate::kernels::sigmoid_inplace)),
        ("softmax", &|y| y.chunks_exact_mut(128).for_each(crate::kernels::softmax_inplace)),
        ("to int8", &|y| { let (q, s) = crate::kernels::pack_rows(y, 64, 512, 64); crate::pool::give_i8(q); crate::pool::give(s); }),
    ];
    for (name, f) in fs {
        let mut best = f64::MAX;
        for _ in 0..rounds * 10 {
            y.copy_from_slice(&x);
            let t = std::time::Instant::now();
            f(std::hint::black_box(&mut y));
            best = best.min(t.elapsed().as_nanos() as f64);
        }
        out.push((format!("function {name}"), x.len() as f64 / best));
    }
`]]);
edit('prof.rs', [[`(1500, 384, 1536, 32), `, `(1500, 384, 1536, 32), (51, 512, 512, 64), (51, 512, 1536, 64), (51, 1536, 512, 64), (64, 64, 512, 64), (8, 64, 512, 64), (16, 64, 512, 64), (4, 512, 512, 64), (51, 384, 128, 128), (8, 1172, 512, 512), `]]);
edit('kernels.rs', [
  [`    crate::prof::prof!("mul: f32");`, `    crate::prof::prof!("mul: f32");
    #[cfg(feature = "prof")]
    let _s = crate::prof::Shape::new(("f32", a.len() / b.k, b.k, b.n, 0));`],
  [`        let path = path();
        assert!(!wide ||`, `        #[cfg(feature = "prof")]
        let _s = crate::prof::Shape::new((if wide { "int8 wide" } else if self.int4 { "int4" } else { "int8" }, m, self.k, self.n, self.group));
        #[cfg(not(target_arch = "x86_64"))]
        crate::prof::prof!("mul: int");
        let path = path();
        assert!(!wide ||`],
  [`        if let Some(w) = &self.wide {
            return`, `        #[cfg(feature = "prof")]
        let _s = self.wide.is_none().then(|| crate::prof::Shape::new(("int8 x f32", m, self.k, self.n, 0)));
        if let Some(w) = &self.wide {
            return`],
  [`pub fn pack_rows(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {`, `pub fn pack_rows(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {
    #[cfg(target_arch = "aarch64")]
    crate::prof::prof!("activations to int8");`],
  [`fn pack_act(a: &[f32], m: usize, k: usize, g: usize) -> Act {`, `fn pack_act(a: &[f32], m: usize, k: usize, g: usize) -> Act {
    #[cfg(target_arch = "aarch64")]
    crate::prof::prof!("activations to int8");`],
  [`fn pack_act16(a: &[f32], m: usize, k: usize, g: usize) -> Act {`, `fn pack_act16(a: &[f32], m: usize, k: usize, g: usize) -> Act {
    #[cfg(target_arch = "aarch64")]
    crate::prof::prof!("activations to 16 bits");`],
  [`fn pack_rows16(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {`, `fn pack_rows16(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {
    #[cfg(target_arch = "aarch64")]
    crate::prof::prof!("activations to 16 bits");`],
  [`pub fn gemm_attn_qk(q: &[f32], rows: usize, k: &[f32], tk: usize, dh: usize, k_stride: usize, col0: usize) -> Vec<f32> {`, `pub fn gemm_attn_qk(q: &[f32], rows: usize, k: &[f32], tk: usize, dh: usize, k_stride: usize, col0: usize) -> Vec<f32> {
    crate::prof::prof!("attention Q K, packing");`],
  [`pub fn gemm_attn_wv(att: &[f32], rows: usize, tk: usize, v: &[f32], dh: usize, v_stride: usize, col0: usize) -> Vec<f32> {`, `pub fn gemm_attn_wv(att: &[f32], rows: usize, tk: usize, v: &[f32], dh: usize, v_stride: usize, col0: usize) -> Vec<f32> {
    crate::prof::prof!("attention W V, packing");`],
]);
