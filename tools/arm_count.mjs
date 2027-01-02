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
