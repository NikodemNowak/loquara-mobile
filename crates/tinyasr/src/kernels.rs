//! Matrix kernels. Float: the micro-kernel is explicit NEON on aarch64; elsewhere it is written so LLVM
//! auto-vectorizes it (SIMD128 on wasm, SSE on x86-64). Integer weights (`Quant`): see below.

use alloc::vec;
use alloc::vec::Vec;

#[cfg(not(feature = "std"))]
use crate::compat::F32Ext;

// Micro-kernel tile: MR rows x NR columns of accumulators. aarch64 has 32 vector registers
// (4x16 = 16 accumulators); wasm SIMD / x86-64 SSE have 16 (2x16 = 8).
const NR: usize = 16; // output columns per panel
#[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux")))]
const MR: usize = 2; // output rows per micro-kernel call (16 q registers: 2x16 = 8 accumulators)
#[cfg(target_arch = "aarch64")]
const MR: usize = 5; // output rows per micro-kernel call (5x4 = 20 acc + 5 a + 4 b = 29 <= 32 q registers, zero spills)
#[cfg(target_arch = "wasm32")]
const MR: usize = 3; // output rows per micro-kernel call (3x4 = 12 acc + 4 panel <= 16 registers on x86/arm64 V8)
#[cfg(not(any(target_arch = "aarch64", target_arch = "wasm32", all(target_arch = "arm", any(target_os = "android", target_os = "linux")))))]
const MR: usize = 6; // output rows per micro-kernel call
const MB: usize = 64; // rows per cache block
/// Rows up to which x86-64 multiplies integer weights widened in registers (more: widened once per cache block).
#[cfg(target_arch = "x86_64")]
const SMALL: usize = 16;

/// Right-hand matrix packed into panels of NR output columns, k-major inside a panel, so the
/// micro-kernel reads NR contiguous weights per k step (outer-product form, no reductions).
pub struct Packed {
    pub n: usize,
    pub k: usize,
    data: Vec<f32>, // ceil(n / NR) panels x k x NR, zero-padded
}

impl Packed {
    /// From b (n x k): row j holds the weights of output column j (PyTorch Linear layout).
    pub fn from_rows(b: &[f32], n: usize, k: usize) -> Packed {
        let mut data = vec![0.0; n.div_ceil(NR) * k * NR];
        for j in 0..n {
            let (panel, l) = (j / NR, j % NR);
            for (p, v) in b[j * k..(j + 1) * k].iter().enumerate() {
                data[(panel * k + p) * NR + l] = *v;
            }
        }
        Packed { n, k, data }
    }

    /// From a (n x k) row slice at column offset `col0` inside rows of stride `stride`.
    pub fn from_strided_rows(b: &[f32], n: usize, k: usize, stride: usize, col0: usize) -> Packed {
        let mut data = vec![0.0; n.div_ceil(NR) * k * NR];
        for j in 0..n {
            let (panel, l) = (j / NR, j % NR);
            let row = &b[j * stride + col0..j * stride + col0 + k];
            for (p, &v) in row.iter().enumerate() {
                data[(panel * k + p) * NR + l] = v;
            }
        }
        Packed { n, k, data }
    }

    /// From b (k x n), row-major (avoids transposing before packing).
    pub fn from_cols(b: &[f32], k: usize, n: usize) -> Packed {
        Self::from_strided_cols(b, k, n, n, 0)
    }

    /// From a (k x n) column slice at offset `col0` inside rows of stride `stride`.
    pub fn from_strided_cols(b: &[f32], k: usize, n: usize, stride: usize, col0: usize) -> Packed {
        let mut data = vec![0.0; n.div_ceil(NR) * k * NR];
        let np = n / NR;
        for p in 0..k {
            let row = &b[p * stride + col0..p * stride + col0 + n];
            for panel in 0..np {
                let dst = (panel * k + p) * NR;
                data[dst..dst + NR].copy_from_slice(&row[panel * NR..(panel + 1) * NR]);
            }
            let j0 = np * NR;
            if j0 < n {
                let dst = (np * k + p) * NR;
                data[dst..dst + (n - j0)].copy_from_slice(&row[j0..n]);
            }
        }
        Packed { n, k, data }
    }

    fn panel(&self, i: usize) -> &[f32] {
        &self.data[i * self.k * NR..(i + 1) * self.k * NR]
    }
}

/// out (m x n) = a (m x k) * B (+ bias per column).
pub fn gemm(a: &[f32], m: usize, b: &Packed, bias: Option<&[f32]>) -> Vec<f32> {
    let (n, k) = (b.n, b.k);
    assert!(a.len() >= m * k);
    let mut out = crate::pool::any(m * n); // every value is written
    gemm_rows(&a[..m * k], b, bias, &mut out);
    out
}

/// `gemm` into out (m x n, written whole).
pub fn gemm_into(a: &[f32], m: usize, b: &Packed, bias: Option<&[f32]>, out: &mut [f32]) {
    assert!(a.len() >= m * b.k && out.len() == m * b.n);
    gemm_rows(&a[..m * b.k], b, bias, out);
}

fn gemm_rows(a: &[f32], b: &Packed, bias: Option<&[f32]>, out: &mut [f32]) {
    crate::prof::prof!("mul: f32");
    blocked(a, b, bias, out);
}

/// Weights as panels of NR output columns, k-major inside a panel (see `Packed`).
trait Panels {
    fn n(&self) -> usize;
    fn k(&self) -> usize;
    /// Panel `jp`: stored, or widened into `scratch` (k x NR).
    fn panel<'s>(&'s self, jp: usize, scratch: &'s mut [f32]) -> &'s [f32];
    /// Whether `panel` needs the scratch (false: it may be empty).
    fn widens(&self) -> bool {
        true
    }
}

impl Panels for Packed {
    fn n(&self) -> usize {
        self.n
    }
    fn k(&self) -> usize {
        self.k
    }
    fn panel<'s>(&'s self, jp: usize, _: &'s mut [f32]) -> &'s [f32] {
        Packed::panel(self, jp)
    }
    fn widens(&self) -> bool {
        false
    }
}

/// The cache-blocked loop around the micro-kernel: blocks of MB rows of `a`, one weight panel at a time.
#[inline(never)]
fn blocked(a: &[f32], b: &(dyn Panels + Sync), bias: Option<&[f32]>, out: &mut [f32]) {
    let (n, k) = (b.n(), b.k());
    let m = a.len() / k;
    // blocks of rows are independent: one task each
    let mb = crate::par::block_rows(m, MB);
    crate::par::chunks_mut(out, mb * n, m * n * k, |blk, out| {
        let i0 = blk * mb;
        let i1 = (i0 + mb).min(m);
        let mut scratch = vec![0f32; if b.widens() { k * NR } else { 0 }];
        for jp in 0..n.div_ceil(NR) {
            let panel = b.panel(jp, &mut scratch);
            let j0 = jp * NR;
            let cols = NR.min(n - j0);
            let mut init = [0f32; NR];
            if let Some(bias) = bias {
                init[..cols].copy_from_slice(&bias[j0..j0 + cols]);
            }
            let o = &mut out[j0..];
            #[cfg(target_arch = "x86_64")]
            #[allow(unsafe_code)]
            // SAFETY: the level was detected on this CPU (`x86`)
            match x86() {
                X86::Avx512 => unsafe { x86::rows_avx512(&a[i0 * k..i1 * k], k, panel, &init, o, n, cols) },
                X86::Avx2 | X86::Avx => unsafe { x86::rows_avx(&a[i0 * k..i1 * k], k, panel, &init, o, n, cols) },
                X86::Ssse3 | X86::Sse2 => rows(&a[i0 * k..i1 * k], k, panel, &init, o, n, cols),
            }
            #[cfg(not(target_arch = "x86_64"))]
            rows(&a[i0 * k..i1 * k], k, panel, &init, o, n, cols);
        }
    });
}

/// Rows of `a` (k each) x one panel into the first `cols` columns of `out` (row r at r * stride), MR rows per
/// micro-kernel call. Non-generic and `#[inline(never)]` so `blocked<Packed/Quant/QuantF>` share one copy.
#[inline(never)]
fn rows(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [f32], stride: usize, cols: usize) {
    let m = a.len() / k;
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    let mut tile = [[0f32; NR]; MR];
    let mut i = 0;
    while i < m {
        let rows = MR.min(m - i);
        #[cfg(target_arch = "aarch64")]
        {
            if cols == NR {
                let a_slice = &a[i * k..(i + rows) * k];
                let o_slice = &mut out[i * stride..];
                match rows {
                    5 => kernel_store::<5>(a_slice, k, panel, init, o_slice, stride),
                    4 => kernel_store::<4>(a_slice, k, panel, init, o_slice, stride),
                    3 => kernel_store::<3>(a_slice, k, panel, init, o_slice, stride),
                    2 => kernel_store::<2>(a_slice, k, panel, init, o_slice, stride),
                    _ => kernel_store::<1>(a_slice, k, panel, init, o_slice, stride),
                }
                i += rows;
                continue;
            }
            for r in 0..rows {
                let mut one = [[0f32; NR]; 1];
                kernel::<1>(&a[(i + r) * k..(i + r + 1) * k], k, panel, init, &mut one);
                out[(i + r) * stride..(i + r) * stride + cols].copy_from_slice(&one[0][..cols]);
            }
            i += rows;
            continue;
        }
        #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
        {
            if cols == NR {
                let a_slice = &a[i * k..(i + rows) * k];
                let o_slice = &mut out[i * stride..];
                match rows {
                    3 => kernel_store::<3>(a_slice, k, panel, init, o_slice, stride),
                    2 => kernel_store::<2>(a_slice, k, panel, init, o_slice, stride),
                    _ => kernel_store::<1>(a_slice, k, panel, init, o_slice, stride),
                }
                i += rows;
                continue;
            }
            for r in 0..rows {
                let mut one = [[0f32; NR]; 1];
                kernel::<1>(&a[(i + r) * k..(i + r + 1) * k], k, panel, init, &mut one);
                out[(i + r) * stride..(i + r) * stride + cols].copy_from_slice(&one[0][..cols]);
            }
            i += rows;
            continue;
        }
        #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
        {
            if rows == MR {
                kernel::<MR>(&a[i * k..(i + MR) * k], k, panel, init, &mut tile);
            } else {
                for r in 0..rows {
                    let mut one = [[0f32; NR]; 1];
                    kernel::<1>(&a[(i + r) * k..(i + r + 1) * k], k, panel, init, &mut one);
                    tile[r] = one[0];
                }
            }
            for r in 0..rows {
                out[(i + r) * stride..(i + r) * stride + cols].copy_from_slice(&tile[r][..cols]);
            }
            i += rows;
        }
    }
}

/// WASM SIMD128 f32 micro-kernel storing directly to `out` with row stride `stride` (no stack round-trip).
#[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel_store<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [f32], stride: usize) {
    use core::arch::wasm32::*;
    assert!(a.len() >= R * k && panel.len() >= k * NR && (R == 0 || (R - 1) * stride + NR <= out.len()));
    // SAFETY: simd128 is enabled; slice lengths and output stride bounds are asserted above.
    unsafe {
        let i0 = v128_load(init.as_ptr() as *const v128);
        let i1 = v128_load(init.as_ptr().add(4) as *const v128);
        let i2 = v128_load(init.as_ptr().add(8) as *const v128);
        let i3 = v128_load(init.as_ptr().add(12) as *const v128);
        let mut acc = [[i0, i1, i2, i3]; R];
        let bp0 = panel.as_ptr();
        let ap0 = a.as_ptr();
        for p in 0..k {
            let bp = bp0.add(p * NR);
            let b0 = v128_load(bp as *const v128);
            let b1 = v128_load(bp.add(4) as *const v128);
            let b2 = v128_load(bp.add(8) as *const v128);
            let b3 = v128_load(bp.add(12) as *const v128);
            for r in 0..R {
                let x = f32x4_splat(*ap0.add(r * k + p));
                acc[r][0] = wasm::fmadd(x, b0, acc[r][0]);
                acc[r][1] = wasm::fmadd(x, b1, acc[r][1]);
                acc[r][2] = wasm::fmadd(x, b2, acc[r][2]);
                acc[r][3] = wasm::fmadd(x, b3, acc[r][3]);
            }
        }
        let op0 = out.as_mut_ptr();
        for r in 0..R {
            let op = op0.add(r * stride);
            v128_store(op as *mut v128, acc[r][0]);
            v128_store(op.add(4) as *mut v128, acc[r][1]);
            v128_store(op.add(8) as *mut v128, acc[r][2]);
            v128_store(op.add(12) as *mut v128, acc[r][3]);
        }
    }
}

/// WASM SIMD128 f32 micro-kernel: R rows x 16 columns (uses relaxed FMA when available).
#[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    use core::arch::wasm32::*;
    assert!(a.len() >= R * k && panel.len() >= k * NR);
    // SAFETY: simd128 is enabled; slice lengths are asserted above.
    unsafe {
        let i0 = v128_load(init.as_ptr() as *const v128);
        let i1 = v128_load(init.as_ptr().add(4) as *const v128);
        let i2 = v128_load(init.as_ptr().add(8) as *const v128);
        let i3 = v128_load(init.as_ptr().add(12) as *const v128);
        let mut acc = [[i0, i1, i2, i3]; R];
        let bp0 = panel.as_ptr();
        let ap0 = a.as_ptr();
        for p in 0..k {
            let bp = bp0.add(p * NR);
            let b0 = v128_load(bp as *const v128);
            let b1 = v128_load(bp.add(4) as *const v128);
            let b2 = v128_load(bp.add(8) as *const v128);
            let b3 = v128_load(bp.add(12) as *const v128);
            for r in 0..R {
                let x = f32x4_splat(*ap0.add(r * k + p));
                acc[r][0] = wasm::fmadd(x, b0, acc[r][0]);
                acc[r][1] = wasm::fmadd(x, b1, acc[r][1]);
                acc[r][2] = wasm::fmadd(x, b2, acc[r][2]);
                acc[r][3] = wasm::fmadd(x, b3, acc[r][3]);
            }
        }
        for r in 0..R {
            let op = out[r].as_mut_ptr();
            v128_store(op as *mut v128, acc[r][0]);
            v128_store(op.add(4) as *mut v128, acc[r][1]);
            v128_store(op.add(8) as *mut v128, acc[r][2]);
            v128_store(op.add(12) as *mut v128, acc[r][3]);
        }
    }
}

/// out = init + rows(a) x panel, for R rows of `a` (each k long) and one panel of NR columns.
#[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"), all(target_arch = "arm", any(target_os = "android", target_os = "linux")))))]
#[inline(always)]
fn kernel<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    let rows: [&[f32]; R] = core::array::from_fn(|r| &a[r * k..(r + 1) * k]);
    let mut acc = [*init; R];
    for (p, b) in panel[..k * NR].chunks_exact(NR).enumerate() {
        for r in 0..R {
            let x = rows[r][p];
            for l in 0..NR {
                acc[r][l] += x * b[l];
            }
        }
    }
    *out = acc;
}

/// ARMv7 NEON version: R x 16 accumulators in q registers (R <= 2: 8 accumulators + 4 panel vectors + 2 broadcasts = 14 of 16 q registers).
#[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux")))]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    const { assert!(NR == 16 && (R == 1 || R == 2)) };
    assert!(a.len() >= R * k && panel.len() >= k * NR);
    if k == 0 {
        *out = [*init; R];
        return;
    }
    // SAFETY: ARMv7 NEON is enabled; pointers stay inside the asserted slices.
    unsafe {
        if R == 2 {
            core::arch::asm!(
                "vld1.32 {{d0, d1, d2, d3}}, [{ip}]!",
                "vld1.32 {{d4, d5, d6, d7}}, [{ip}]",
                "vmov q4, q0",
                "vmov q5, q1",
                "vmov q6, q2",
                "vmov q7, q3",
                "2:",
                "vld1.32 {{d16, d17, d18, d19}}, [{bp}]!",
                "vld1.32 {{d20, d21, d22, d23}}, [{bp}]!",
                "vld1.32 {{d24[], d25[]}}, [{ap0}]!",
                "vld1.32 {{d26[], d27[]}}, [{ap1}]!",
                "vmla.f32 q0, q8, q12",
                "vmla.f32 q1, q9, q12",
                "vmla.f32 q2, q10, q12",
                "vmla.f32 q3, q11, q12",
                "vmla.f32 q4, q8, q13",
                "vmla.f32 q5, q9, q13",
                "vmla.f32 q6, q10, q13",
                "vmla.f32 q7, q11, q13",
                "subs {rem}, {rem}, #1",
                "bne 2b",
                "vst1.32 {{d0, d1, d2, d3}}, [{op0}]!",
                "vst1.32 {{d4, d5, d6, d7}}, [{op0}]",
                "vst1.32 {{d8, d9, d10, d11}}, [{op1}]!",
                "vst1.32 {{d12, d13, d14, d15}}, [{op1}]",
                ip = inout(reg) init.as_ptr() => _,
                bp = inout(reg) panel.as_ptr() => _,
                ap0 = inout(reg) a.as_ptr() => _,
                ap1 = inout(reg) a.as_ptr().add(k) => _,
                op0 = inout(reg) out[0].as_mut_ptr() => _,
                op1 = inout(reg) out[1].as_mut_ptr() => _,
                rem = inout(reg) k => _,
                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                out("q4") _, out("q5") _, out("q6") _, out("q7") _,
                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                out("q12") _, out("q13") _,
                options(nostack),
            );
        } else {
            core::arch::asm!(
                "vld1.32 {{d0, d1, d2, d3}}, [{ip}]!",
                "vld1.32 {{d4, d5, d6, d7}}, [{ip}]",
                "2:",
                "vld1.32 {{d16, d17, d18, d19}}, [{bp}]!",
                "vld1.32 {{d20, d21, d22, d23}}, [{bp}]!",
                "vld1.32 {{d24[], d25[]}}, [{ap0}]!",
                "vmla.f32 q0, q8, q12",
                "vmla.f32 q1, q9, q12",
                "vmla.f32 q2, q10, q12",
                "vmla.f32 q3, q11, q12",
                "subs {rem}, {rem}, #1",
                "bne 2b",
                "vst1.32 {{d0, d1, d2, d3}}, [{op0}]!",
                "vst1.32 {{d4, d5, d6, d7}}, [{op0}]",
                ip = inout(reg) init.as_ptr() => _,
                bp = inout(reg) panel.as_ptr() => _,
                ap0 = inout(reg) a.as_ptr() => _,
                op0 = inout(reg) out[0].as_mut_ptr() => _,
                rem = inout(reg) k => _,
                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                out("q12") _,
                options(nostack),
            );
        }
    }
}

/// NEON version: R x 16 accumulators in q registers, fused multiply-add (fmla by element).
#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel_acc<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR]) -> [[core::arch::aarch64::float32x4_t; 4]; R] {
    use core::arch::aarch64::{float32x4_t, vdupq_n_f32, vfmaq_f32, vfmaq_laneq_f32, vld1q_f32};
    const { assert!(NR == 16) };
    assert!(a.len() >= R * k && panel.len() >= k * NR);
    // SAFETY: NEON is mandatory on aarch64; every load stays inside the slices checked above
    // (row r reads a[r*k + p], p < k; panel reads panel[p*16 .. p*16+16], p < k).
    unsafe {
        let ip = init.as_ptr();
        let start: [float32x4_t; 4] = [vld1q_f32(ip), vld1q_f32(ip.add(4)), vld1q_f32(ip.add(8)), vld1q_f32(ip.add(12))];
        let mut acc = [start; R];
        let (ap, bp) = (a.as_ptr(), panel.as_ptr());
        let a_ptrs: [*const f32; R] = core::array::from_fn(|r| ap.add(r * k));
        // 4 k at a time: one load of each row's 4 values, used by lane (the same multiply-adds in the same order)
        macro_rules! step {
            ($l:literal, $p:expr, $av:expr) => {
                let b = bp.add($p * NR);
                let (b0, b1, b2, b3) = (vld1q_f32(b), vld1q_f32(b.add(4)), vld1q_f32(b.add(8)), vld1q_f32(b.add(12)));
                for (acc, x) in acc.iter_mut().zip($av.iter()) {
                    acc[0] = vfmaq_laneq_f32::<$l>(acc[0], b0, *x);
                    acc[1] = vfmaq_laneq_f32::<$l>(acc[1], b1, *x);
                    acc[2] = vfmaq_laneq_f32::<$l>(acc[2], b2, *x);
                    acc[3] = vfmaq_laneq_f32::<$l>(acc[3], b3, *x);
                }
            };
        }
        let k4 = k / 4 * 4;
        let mut p = 0;
        while p < k4 {
            let av: [float32x4_t; R] = core::array::from_fn(|r| vld1q_f32(a_ptrs[r].add(p)));
            step!(0, p, av);
            step!(1, p + 1, av);
            step!(2, p + 2, av);
            step!(3, p + 3, av);
            p += 4;
        }
        for p in k4..k {
            let b = bp.add(p * NR);
            let (b0, b1, b2, b3) = (vld1q_f32(b), vld1q_f32(b.add(4)), vld1q_f32(b.add(8)), vld1q_f32(b.add(12)));
            for (r, acc) in acc.iter_mut().enumerate() {
                let x = vdupq_n_f32(*a_ptrs[r].add(p));
                acc[0] = vfmaq_f32(acc[0], b0, x);
                acc[1] = vfmaq_f32(acc[1], b1, x);
                acc[2] = vfmaq_f32(acc[2], b2, x);
                acc[3] = vfmaq_f32(acc[3], b3, x);
            }
        }
        acc
    }
}

#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    use core::arch::aarch64::vst1q_f32;
    let acc = kernel_acc::<R>(a, k, panel, init);
    // SAFETY: out has R rows of NR=16 floats.
    unsafe {
        for (o, acc) in out.iter_mut().zip(&acc) {
            for (j, v) in acc.iter().enumerate() {
                vst1q_f32(o.as_mut_ptr().add(4 * j), *v);
            }
        }
    }
}

#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel_store<const R: usize>(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [f32], stride: usize) {
    use core::arch::aarch64::vst1q_f32;
    assert!(out.len() >= (R - 1) * stride + NR);
    let acc = kernel_acc::<R>(a, k, panel, init);
    // SAFETY: out has at least (R - 1) * stride + NR floats (asserted).
    unsafe {
        let op = out.as_mut_ptr();
        for (r, acc) in acc.iter().enumerate() {
            let row = op.add(r * stride);
            vst1q_f32(row, acc[0]);
            vst1q_f32(row.add(4), acc[1]);
            vst1q_f32(row.add(8), acc[2]);
            vst1q_f32(row.add(12), acc[3]);
        }
    }
}

/// exp for x <= ~88 via 2^x = 2^i * 2^f with a degree-5 polynomial (rel. err ~2e-7).
/// Branch-free so loops over it vectorize, unlike the libm call.
#[inline(always)]
#[allow(clippy::approx_constant)] // polynomial coefficients, not ln 2
pub fn exp(x: f32) -> f32 {
    let t = (x * core::f32::consts::LOG2_E).clamp(-126.0, 126.0);
    #[cfg(not(target_arch = "x86_64"))]
    let i = t.floor();
    // floor without SSE4.1 (a libm call): t rounded to an integer by adding and taking away 1.5 * 2^23 (exact for
    // |t| < 2^22), one less if that rounded up; the same bits (for t = -0, f below is the same 0)
    #[cfg(target_arch = "x86_64")]
    let i = {
        let r = (t + 12_582_912.0) - 12_582_912.0;
        if r > t { r - 1.0 } else { r }
    };
    let f = t - i;
    let p = 1.0 + f * (0.693_147_2 + f * (0.240_226_5 + f * (0.055_504_11 + f * (0.009_618_129 + f * 0.001_333_355))));
    // 2^i: the biased exponent i + 127 (an integer in 1..=253) read off the mantissa of i + 127 + 2^23, which is exact;
    // the same bits as `(i as i32 + 127) << 23`, but a saturating float -> int cast does not vectorize
    f32::from_bits(((i + 127.0 + 8_388_608.0).to_bits() - 0x4b00_0000) << 23) * p
}

/// ln for x > 0 (normal): x = m 2^e with m in [sqrt(1/2), sqrt 2), ln m = 2 atanh(s), s = (m - 1) / (m + 1), as an odd
/// series to s^11 (|s| < 0.172: rel. err < 1e-8). Branch-free so loops over it vectorize, unlike the libm call.
#[inline(always)]
pub fn ln(x: f32) -> f32 {
    let b = x.to_bits();
    // exponent relative to sqrt(1/2), so the mantissa lands in [sqrt(1/2), sqrt 2)
    let e = ((b.wrapping_sub(0x3f35_04f3)) as i32) >> 23;
    let m = f32::from_bits(b.wrapping_sub((e as u32) << 23));
    let s = (m - 1.0) / (m + 1.0);
    let z = s * s;
    let p = 2.0 + z * (0.666_666_7 + z * (0.4 + z * (0.285_714_3 + z * (0.222_222_2 + z * 0.181_818_2))));
    e as f32 * core::f32::consts::LN_2 + s * p
}

/// What the aarch64 functions below share: several vectors of 4 at a time.
#[cfg(target_arch = "aarch64")]
#[allow(unsafe_code, clippy::approx_constant)]
mod four {
    use core::arch::aarch64::*;

    /// Vectors in lockstep, to fill the time a fused multiply-add waits for the one before.
    pub const LANES: usize = 6;
    pub type V<const W: usize> = [float32x4_t; W];

    /// For the tables of `horner`.
    pub const fn constant(v: f32) -> float32x4_t {
        // SAFETY: a vector is 4 floats.
        unsafe { core::mem::transmute([v; 4]) }
    }

    #[inline(always)]
    pub fn splat(v: f32) -> float32x4_t {
        // SAFETY: NEON is mandatory on aarch64.
        unsafe { vdupq_n_f32(v) }
    }

    #[inline(always)]
    pub fn each<const W: usize>(f: impl Fn(usize) -> float32x4_t) -> V<W> {
        core::array::from_fn(f)
    }

    /// A constant for a fused multiply-add, which overwrites it: read from memory every time, as a load takes none of the
    /// vector pipes and the copy of a register does. In assembly, or the compiler makes it that copy.
    #[inline(always)]
    pub fn again(c: &float32x4_t) -> float32x4_t {
        if cfg!(target_vendor = "apple") {
            return *c; // where the copy takes none either
        }
        let v;
        // SAFETY: reads the 16 bytes of c.
        unsafe { core::arch::asm!("ldr {v:q}, [{c}]", v = lateout(vreg) v, c = in(reg) c as *const float32x4_t, options(nostack, preserves_flags, readonly)) };
        v
    }

    /// (top x + c[0]) x + c[1] .., fused.
    #[inline(always)]
    pub fn horner<const N: usize, const W: usize>(x: V<W>, top: f32, c: &[float32x4_t; N]) -> V<W> {
        let mut p = [splat(top); W];
        for c in c {
            // SAFETY: NEON is mandatory on aarch64.
            p = each::<W>(|l| unsafe { vfmaq_f32(again(c), p[l], x[l]) });
        }
        p
    }

    /// 2^t for t in -126..=126: a polynomial of the fraction, and the integer part added to its exponent (the polynomial is
    /// in 1..2, so this is the product with 2^i, exactly).
    #[inline(always)]
    pub fn exp2<const W: usize>(t: V<W>) -> V<W> {
        static C: [float32x4_t; 5] = [constant(0.009_618_129), constant(0.055_504_11), constant(0.240_226_5), constant(0.693_147_2), constant(1.0)];
        // SAFETY: NEON is mandatory on aarch64.
        unsafe {
            let i = each::<W>(|l| vrndmq_f32(t[l]));
            let p = horner(each::<W>(|l| vsubq_f32(t[l], i[l])), 0.001_333_355, &C);
            each::<W>(|l| vreinterpretq_f32_s32(vaddq_s32(vreinterpretq_s32_f32(p[l]), vcvtq_n_s32_f32::<23>(i[l]))))
        }
    }

    /// `f` of the values of x, LANES vectors at a time, in place, up to the last multiple of 16; how many values that was.
    #[inline(always)]
    pub fn map(x: &mut [f32], f: impl Fn(V<LANES>) -> V<LANES>) -> usize {
        let go = |c: &mut [f32; 4 * LANES]| {
            let p = c.as_mut_ptr();
            // SAFETY: the floats of c; NEON is mandatory on aarch64.
            unsafe {
                let y = f(each(|l| vld1q_f32(p.add(4 * l))));
                for (l, y) in y.into_iter().enumerate() {
                    vst1q_f32(p.add(4 * l), y);
                }
            }
        };
        let n = x.len() / 16 * 16;
        let (chunks, rest) = x[..n].as_chunks_mut();
        chunks.iter_mut().for_each(go);
        if !rest.is_empty() {
            let mut c = [0.0; 4 * LANES];
            c[..rest.len()].copy_from_slice(rest);
            go(&mut c);
            rest.copy_from_slice(&c[..rest.len()]);
        }
        n
    }
}

/// Shared NEON core for `swoosh` (`a=1, b=1`) and `swash` (`a=0.25, b=4, shift=1, c=0.07831542`);
/// trailing `< 16` values use scalar fallback.
#[cfg(target_arch = "aarch64")]
#[allow(unsafe_code, clippy::approx_constant)]
fn swoosh_affine4(x: &mut [f32], a: f32, b: f32, shift: f32, c: f32) {
    use core::arch::aarch64::*;
    use four::{LANES, again, constant, each, splat};
    static C: [float32x4_t; 7] = [constant(0.036_084_52), constant(-0.095_322_49), constant(0.167_647_85), constant(-0.240_730_76), constant(0.331_798_26), constant(-0.499_874_06), constant(0.999_996_4)];
    let (v_a, v_b, v_nshift, v_nc) = (splat(a), splat(b), splat(-shift), splat(-c));
    let (v_008, v_zero, v_nlog2e, v_n126) = (splat(0.08), splat(0.0), splat(-core::f32::consts::LOG2_E), splat(-126.0));
    // SAFETY: NEON is mandatory on aarch64.
    let n16 = four::map(x, |v| unsafe {
        let y = each::<LANES>(|l| vfmaq_f32(again(&v_nshift), v[l], v_b));
        let e = four::exp2(each::<LANES>(|l| vmaxq_f32(vmulq_f32(vabsq_f32(y[l]), v_nlog2e), v_n126)));
        let q = four::horner(e, -0.006_452_612_6, &C);
        let sp = each::<LANES>(|l| vfmaq_f32(vmaxq_f32(y[l], v_zero), e[l], q[l]));
        each::<LANES>(|l| vfmsq_f32(vfmaq_f32(again(&v_nc), v_a, sp[l]), v_008, v[l]))
    });
    for v in &mut x[n16..] {
        let y = b * *v - shift;
        let sp = y.max(0.0) + ln(1.0 + exp(-y.abs()));
        *v = a * sp - 0.08 * *v - c;
    }
}

/// `swoosh` (model.rs) on NEON / WASM SIMD128: softplus(v - shift) - 0.08 v - c. x.len() a multiple of 4.
#[cfg(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128")))]
pub fn swoosh4(x: &mut [f32], shift: f32, c: f32) {
    assert!(x.len() % 4 == 0);
    #[cfg(target_arch = "aarch64")]
    swoosh_affine4(x, 1.0, 1.0, shift, c);
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    wasm::swoosh_affine4(x, 1.0, 1.0, shift, c);
}

/// `swash` (zapformer.rs) on NEON / WASM SIMD128: 0.25 * softplus(4*v - 1.0) - 0.08*v - 0.07831542.
#[cfg(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128")))]
pub fn swash4(x: &mut [f32]) {
    assert!(x.len() % 4 == 0);
    #[cfg(target_arch = "aarch64")]
    swoosh_affine4(x, 0.25, 4.0, 1.0, 0.078_315_42);
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    wasm::swoosh_affine4(x, 0.25, 4.0, 1.0, 0.078_315_42);
}

/// `silu` (zapformer.rs) on WASM SIMD128: v / (1 + exp(-v)).
#[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
pub fn silu4(x: &mut [f32]) {
    assert!(x.len() % 4 == 0);
    wasm::logistic4(x, true);
}

/// `sigmoid` in place, vectorized on aarch64 NEON and WASM SIMD128: 1 / (1 + exp(-v)).
pub fn sigmoid_inplace(x: &mut [f32]) {
    #[cfg(target_arch = "aarch64")]
    {
        logistic_neon(x, false);
        return;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        let n4 = x.len() / 4 * 4;
        wasm::logistic4(&mut x[..n4], false);
        for v in &mut x[n4..] {
            *v = sigmoid(*v);
        }
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    for v in x.iter_mut() {
        *v = sigmoid(*v);
    }
}

/// `silu` (zapformer.rs) on NEON: v / (1 + exp(-v)).
#[cfg(target_arch = "aarch64")]
pub fn silu4(x: &mut [f32]) {
    assert!(x.len() % 4 == 0);
    logistic_neon(x, true);
}

#[cfg(target_arch = "aarch64")]
#[inline(never)]
#[allow(unsafe_code, clippy::approx_constant)]
fn logistic_neon(x: &mut [f32], mul_x: bool) {
    use core::arch::aarch64::*;
    use four::{LANES, each, splat};
    let (v_nlog2e, v_126, v_n126, v_one) = (splat(-core::f32::consts::LOG2_E), splat(126.0), splat(-126.0), splat(1.0));
    // SAFETY: NEON is mandatory on aarch64.
    let n16 = four::map(x, |v| unsafe {
        let e = four::exp2(each::<LANES>(|l| vmaxq_f32(vminq_f32(vmulq_f32(v[l], v_nlog2e), v_126), v_n126)));
        each::<LANES>(|l| vdivq_f32(if mul_x { v[l] } else { v_one }, vaddq_f32(v_one, e[l])))
    });
    for v in &mut x[n16..] {
        *v = if mul_x { *v * sigmoid(*v) } else { sigmoid(*v) };
    }
}

/// `taps` (model.rs) for the 64 channels from c0 on, held in registers: out = init + the sum of w * x, multiplied, then
/// added (not fused), as the portable loop, which a compiler turns into half as many instructions again, copies between registers.
#[cfg(target_arch = "aarch64")]
#[allow(unsafe_code)]
#[inline(always)]
pub fn taps64<'a>(out: &mut [f32], init: &[f32], c0: usize, taps: impl Iterator<Item = (&'a [f32], &'a [f32])>) {
    use core::arch::aarch64::*;
    // 16 channels from byte $a (and $b = $a + 32) on
    macro_rules! four {
        ($a:literal $b:literal $v0:literal $v1:literal $v2:literal $v3:literal) => {
            concat!(
                "ldp q16, q17, [{w}, #", $a, "]\nldp q18, q19, [{w}, #", $b, "]\nldp q20, q21, [{x}, #", $a, "]\nldp q22, q23, [{x}, #", $b, "]\n",
                "fmul v16.4s, v16.4s, v20.4s\nfmul v17.4s, v17.4s, v21.4s\nfmul v18.4s, v18.4s, v22.4s\nfmul v19.4s, v19.4s, v23.4s\n",
                "fadd v", $v0, ".4s, v", $v0, ".4s, v16.4s\nfadd v", $v1, ".4s, v", $v1, ".4s, v17.4s\n",
                "fadd v", $v2, ".4s, v", $v2, ".4s, v18.4s\nfadd v", $v3, ".4s, v", $v3, ".4s, v19.4s"
            )
        };
    }
    let (out, init) = (&mut out[c0..c0 + 64], &init[c0..c0 + 64]);
    // SAFETY: NEON is mandatory on aarch64; 64 floats each of init, w, x and out.
    unsafe {
        let mut v: [float32x4_t; 16] = core::array::from_fn(|i| vld1q_f32(init.as_ptr().add(4 * i)));
        for (w, x) in taps {
            let (w, x) = (&w[c0..c0 + 64], &x[c0..c0 + 64]);
            core::arch::asm!(
                four!("0" "32" "0" "1" "2" "3"),
                four!("64" "96" "4" "5" "6" "7"),
                four!("128" "160" "8" "9" "10" "11"),
                four!("192" "224" "12" "13" "14" "15"),
                w = in(reg) w.as_ptr(), x = in(reg) x.as_ptr(),
                inout("v0") v[0], inout("v1") v[1], inout("v2") v[2], inout("v3") v[3], inout("v4") v[4], inout("v5") v[5],
                inout("v6") v[6], inout("v7") v[7], inout("v8") v[8], inout("v9") v[9], inout("v10") v[10], inout("v11") v[11],
                inout("v12") v[12], inout("v13") v[13], inout("v14") v[14], inout("v15") v[15],
                out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _, out("v22") _, out("v23") _,
                options(pure, readonly, nostack, preserves_flags)
            );
        }
        for (i, v) in v.into_iter().enumerate() {
            vst1q_f32(out.as_mut_ptr().add(4 * i), v);
        }
    }
}

/// Grouped 1D conv (group size 4) with ReLU for the decoder:
/// `w` is packed as `(d / 4) * k1 * 16` where for group `g`, tap `k`, input `i in 0..4`, the 4 floats are `o = 4*g + 0..4`.
/// `rows` is `k1` consecutive rows of length `d`, starting at the desired time offset.
/// Writes `out[0..d] = relu(sum_{k,i} w[g,k,i,o] * rows[k*d + 4*g + i])`.
pub fn dec_conv_g4(w: &[f32], rows: &[f32], d: usize, k1: usize, out: &mut [f32]) {
    assert!(d % 4 == 0 && out.len() >= d && rows.len() >= k1 * d && w.len() >= (d / 4) * k1 * 16);
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; all slice lengths are asserted above.
    unsafe {
        use core::arch::aarch64::*;
        let zero = vdupq_n_f32(0.0);
        let ng = d / 4;
        let wp0 = w.as_ptr();
        let rp0 = rows.as_ptr();
        let op = out.as_mut_ptr();
        for g in 0..ng {
            let mut acc = zero;
            let mut wp = wp0.add(g * k1 * 16);
            let mut rp = rp0.add(g * 4);
            for _ in 0..k1 {
                let x = vld1q_f32(rp);
                let w0 = vld1q_f32(wp);
                let w1 = vld1q_f32(wp.add(4));
                let w2 = vld1q_f32(wp.add(8));
                let w3 = vld1q_f32(wp.add(12));
                acc = vfmaq_laneq_f32::<0>(acc, w0, x);
                acc = vfmaq_laneq_f32::<1>(acc, w1, x);
                acc = vfmaq_laneq_f32::<2>(acc, w2, x);
                acc = vfmaq_laneq_f32::<3>(acc, w3, x);
                wp = wp.add(16);
                rp = rp.add(d);
            }
            vst1q_f32(op.add(g * 4), vmaxq_f32(acc, zero));
        }
        return;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        wasm::dec_conv_g4(w, rows, d, k1, out);
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    {
        let ng = d / 4;
        for g in 0..ng {
            let mut acc = [0.0f32; 4];
            for k in 0..k1 {
                let x = &rows[k * d + g * 4..k * d + g * 4 + 4];
                let wb = (g * k1 + k) * 16;
                for i in 0..4 {
                    let xi = x[i];
                    for l in 0..4 {
                        acc[l] += w[wb + i * 4 + l] * xi;
                    }
                }
            }
            for l in 0..4 {
                out[g * 4 + l] = acc[l].max(0.0);
            }
        }
    }
}

/// In-place softmax over `x`, vectorized on aarch64 (4 vectors in lockstep).
pub fn softmax_inplace(x: &mut [f32]) {
    crate::prof::prof!("softmax");
    if x.is_empty() {
        return;
    }
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code, clippy::approx_constant)]
    // SAFETY: NEON is mandatory on aarch64; all accesses are within x's bounds.
    unsafe {
        use core::arch::aarch64::*;
        let n = x.len();
        let n16 = n / 16 * 16;
        let ptr = x.as_mut_ptr();
        // 1. max
        let mut m0 = vdupq_n_f32(f32::MIN);
        let mut m1 = m0;
        let mut m2 = m0;
        let mut m3 = m0;
        let mut p = ptr;
        let end16 = ptr.add(n16);
        while p < end16 {
            m0 = vmaxq_f32(m0, vld1q_f32(p));
            m1 = vmaxq_f32(m1, vld1q_f32(p.add(4)));
            m2 = vmaxq_f32(m2, vld1q_f32(p.add(8)));
            m3 = vmaxq_f32(m3, vld1q_f32(p.add(12)));
            p = p.add(16);
        }
        let mut max = vmaxvq_f32(vmaxq_f32(vmaxq_f32(m0, m1), vmaxq_f32(m2, m3)));
        for &v in &x[n16..] {
            if v > max {
                max = v;
            }
        }
        // 2. exp(v - max) and sum
        let (v_max, v_log2e, v_n126) = (vdupq_n_f32(max), vdupq_n_f32(core::f32::consts::LOG2_E), vdupq_n_f32(-126.0));
        let mut s = [vdupq_n_f32(0.0); 4];
        p = ptr;
        while p < end16 {
            let t = four::each::<4>(|l| vmaxq_f32(vmulq_f32(vsubq_f32(vld1q_f32(p.add(4 * l)), v_max), v_log2e), v_n126));
            let e = four::exp2(t);
            for l in 0..4 {
                vst1q_f32(p.add(4 * l), e[l]);
                s[l] = vaddq_f32(s[l], e[l]);
            }
            p = p.add(16);
        }
        let mut sum = vaddvq_f32(vaddq_f32(vaddq_f32(s[0], s[1]), vaddq_f32(s[2], s[3])));
        for v in &mut x[n16..] {
            let e = exp(*v - max);
            *v = e;
            sum += e;
        }
        // 3. normalize
        let inv = 1.0 / sum;
        let v_inv = vdupq_n_f32(inv);
        p = ptr;
        while p < end16 {
            vst1q_f32(p, vmulq_f32(vld1q_f32(p), v_inv));
            vst1q_f32(p.add(4), vmulq_f32(vld1q_f32(p.add(4)), v_inv));
            vst1q_f32(p.add(8), vmulq_f32(vld1q_f32(p.add(8)), v_inv));
            vst1q_f32(p.add(12), vmulq_f32(vld1q_f32(p.add(12)), v_inv));
            p = p.add(16);
        }
        for v in &mut x[n16..] {
            *v *= inv;
        }
        return;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        wasm::softmax_inplace(x);
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    vector(#[inline(always)] || {
        let max = max_of(x);
        // exp and the sum of 8 lanes in one pass (each lane in order)
        let mut s = [0f32; 8];
        let (xs, rest) = x.as_chunks_mut::<8>();
        for c in xs {
            for l in 0..8 {
                c[l] = exp(c[l] - max);
                s[l] += c[l];
            }
        }
        for (v, s) in rest.iter_mut().zip(&mut s) {
            *v = exp(*v - max);
            *s += *v;
        }
        let inv = 1.0 / s.iter().sum::<f32>();
        x.iter_mut().for_each(|v| *v *= inv);
    });
}

/// Exact GELU in place, vectorized on aarch64: 0.5 x (1 + erf(x / sqrt 2)).
pub fn gelu_inplace(x: &mut [f32]) {
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code, clippy::approx_constant)]
    // SAFETY: NEON is mandatory on aarch64; all accesses are within x's bounds.
    unsafe {
        use core::arch::aarch64::*;
        use four::{LANES, again, constant, each, splat};
        static C: [float32x4_t; 4] = [constant(-1.453_152), constant(1.421_413_7), constant(-0.284_496_74), constant(0.254_829_6)];
        let (v_inv_sqrt2, v_p, v_one, v_half) = (splat(core::f32::consts::FRAC_1_SQRT_2), splat(0.327_591_1), splat(1.0), splat(0.5));
        let (v_nlog2e, v_n126, v_sign) = (splat(-core::f32::consts::LOG2_E), splat(-126.0), vdupq_n_u32(0x8000_0000));
        let n16 = four::map(x, |x| {
            let z = each::<LANES>(|l| vmulq_f32(x[l], v_inv_sqrt2));
            let t = each::<LANES>(|l| vdivq_f32(v_one, vfmaq_f32(again(&v_one), v_p, vabsq_f32(z[l]))));
            // exp(-z^2)
            let e = four::exp2(each::<LANES>(|l| vmaxq_f32(vmulq_f32(vmulq_f32(z[l], z[l]), v_nlog2e), v_n126)));
            let q = four::horner(t, 1.061_405_4, &C);
            let erf = each::<LANES>(|l| vfmsq_f32(again(&v_one), vmulq_f32(t[l], q[l]), e[l]));
            // copysign(erf, z) via sign bit of z
            let s = each::<LANES>(|l| vreinterpretq_f32_u32(veorq_u32(vreinterpretq_u32_f32(erf[l]), vandq_u32(vreinterpretq_u32_f32(z[l]), v_sign))));
            each::<LANES>(|l| vmulq_f32(vmulq_f32(v_half, x[l]), vaddq_f32(v_one, s[l])))
        });
        for v in &mut x[n16..] {
            let z = *v * core::f32::consts::FRAC_1_SQRT_2;
            let t = 1.0 / (1.0 + 0.327_591_1 * z.abs());
            let poly = t * (0.254_829_6 + t * (-0.284_496_74 + t * (1.421_413_7 + t * (-1.453_152 + t * 1.061_405_4))));
            let erf = 1.0 - poly * exp(-z * z);
            *v = 0.5 * *v * (1.0 + if z < 0.0 { -erf } else { erf });
        }
        return;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        wasm::gelu_inplace(x);
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    map(x, |v| {
        let z = v * core::f32::consts::FRAC_1_SQRT_2;
        let t = 1.0 / (1.0 + 0.327_591_1 * z.abs());
        let poly = t * (0.254_829_6 + t * (-0.284_496_74 + t * (1.421_413_7 + t * (-1.453_152 + t * 1.061_405_4))));
        let erf = 1.0 - poly * exp(-z * z);
        0.5 * v * (1.0 + if z < 0.0 { -erf } else { erf })
    });
}

/// Sum of `x[i] * x[i]`, vectorized (4 NEON accumulators on aarch64, 8-lane array elsewhere).
#[inline(always)]
pub fn sum_sq(x: &[f32]) -> f32 {
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; all accesses stay within x's bounds.
    unsafe {
        use core::arch::aarch64::*;
        let n = x.len();
        let n16 = n / 16 * 16;
        let ptr = x.as_ptr();
        let mut s0 = vdupq_n_f32(0.0);
        let mut s1 = s0;
        let mut s2 = s0;
        let mut s3 = s0;
        let mut p = ptr;
        let end16 = ptr.add(n16);
        while p < end16 {
            let v0 = vld1q_f32(p);
            let v1 = vld1q_f32(p.add(4));
            let v2 = vld1q_f32(p.add(8));
            let v3 = vld1q_f32(p.add(12));
            s0 = vfmaq_f32(s0, v0, v0);
            s1 = vfmaq_f32(s1, v1, v1);
            s2 = vfmaq_f32(s2, v2, v2);
            s3 = vfmaq_f32(s3, v3, v3);
            p = p.add(16);
        }
        let mut sum = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
        for &v in &x[n16..] {
            sum += v * v;
        }
        return sum;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    return wasm::sum_sq(x);
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    {
        let mut s = [0.0f32; 8];
        for c in x.chunks(8) {
            for (a, &v) in s.iter_mut().zip(c) {
                *a += v * v;
            }
        }
        s.iter().sum()
    }
}

/// Sum of `(x[i] - b[i])^2`, vectorized (4 NEON accumulators on aarch64, 8-lane array elsewhere).
#[inline(always)]
pub fn sum_diff_sq(x: &[f32], b: &[f32]) -> f32 {
    assert!(x.len() == b.len());
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; x and b have identical length (asserted).
    unsafe {
        use core::arch::aarch64::*;
        let n = x.len();
        let n16 = n / 16 * 16;
        let mut xp = x.as_ptr();
        let mut bp = b.as_ptr();
        let end16 = xp.add(n16);
        let mut s0 = vdupq_n_f32(0.0);
        let mut s1 = s0;
        let mut s2 = s0;
        let mut s3 = s0;
        while xp < end16 {
            let d0 = vsubq_f32(vld1q_f32(xp), vld1q_f32(bp));
            let d1 = vsubq_f32(vld1q_f32(xp.add(4)), vld1q_f32(bp.add(4)));
            let d2 = vsubq_f32(vld1q_f32(xp.add(8)), vld1q_f32(bp.add(8)));
            let d3 = vsubq_f32(vld1q_f32(xp.add(12)), vld1q_f32(bp.add(12)));
            s0 = vfmaq_f32(s0, d0, d0);
            s1 = vfmaq_f32(s1, d1, d1);
            s2 = vfmaq_f32(s2, d2, d2);
            s3 = vfmaq_f32(s3, d3, d3);
            xp = xp.add(16);
            bp = bp.add(16);
        }
        let mut sum = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
        for (&v, &bv) in x[n16..].iter().zip(&b[n16..]) {
            let d = v - bv;
            sum += d * d;
        }
        return sum;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    return wasm::sum_diff_sq(x, b);
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    {
        let mut s = [0.0f32; 8];
        for (xc, bc) in x.chunks(8).zip(b.chunks(8)) {
            for ((a, &v), &bv) in s.iter_mut().zip(xc).zip(bc) {
                let d = v - bv;
                *a += d * d;
            }
        }
        s.iter().sum()
    }
}

/// LayerNorm (eps 1e-5) over each row of length `d` in `x`, vectorized on aarch64.
pub fn layer_norm_inplace(x: &mut [f32], d: usize, w: &[f32], b: &[f32]) {
    assert!(w.len() == d && b.len() == d);
    let inv_d = 1.0 / d as f32;
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; every row has length d == w.len() == b.len().
    unsafe {
        use core::arch::aarch64::*;
        let d16 = d / 16 * 16;
        let wp = w.as_ptr();
        let bp = b.as_ptr();
        for r in x.chunks_exact_mut(d) {
            let rp = r.as_mut_ptr();
            let mut s0 = vdupq_n_f32(0.0);
            let mut s1 = s0;
            let mut s2 = s0;
            let mut s3 = s0;
            let mut p = rp as *const f32;
            let end16 = p.add(d16);
            while p < end16 {
                s0 = vaddq_f32(s0, vld1q_f32(p));
                s1 = vaddq_f32(s1, vld1q_f32(p.add(4)));
                s2 = vaddq_f32(s2, vld1q_f32(p.add(8)));
                s3 = vaddq_f32(s3, vld1q_f32(p.add(12)));
                p = p.add(16);
            }
            let mut sum = vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3)));
            for &v in &r[d16..] {
                sum += v;
            }
            let mean = sum * inv_d;
            let v_mean = vdupq_n_f32(mean);
            let mut q0 = vdupq_n_f32(0.0);
            let mut q1 = q0;
            let mut q2 = q0;
            let mut q3 = q0;
            p = rp as *const f32;
            while p < end16 {
                let a0 = vsubq_f32(vld1q_f32(p), v_mean);
                let a1 = vsubq_f32(vld1q_f32(p.add(4)), v_mean);
                let a2 = vsubq_f32(vld1q_f32(p.add(8)), v_mean);
                let a3 = vsubq_f32(vld1q_f32(p.add(12)), v_mean);
                q0 = vfmaq_f32(q0, a0, a0);
                q1 = vfmaq_f32(q1, a1, a1);
                q2 = vfmaq_f32(q2, a2, a2);
                q3 = vfmaq_f32(q3, a3, a3);
                p = p.add(16);
            }
            let mut var = vaddvq_f32(vaddq_f32(vaddq_f32(q0, q1), vaddq_f32(q2, q3)));
            for &v in &r[d16..] {
                let t = v - mean;
                var += t * t;
            }
            let inv = 1.0 / (var * inv_d + 1e-5).sqrt();
            let v_inv = vdupq_n_f32(inv);
            let mut mp = rp;
            let mut wq = wp;
            let mut bq = bp;
            let end_m = rp.add(d16);
            while mp < end_m {
                let a0 = vmulq_f32(vsubq_f32(vld1q_f32(mp), v_mean), v_inv);
                let a1 = vmulq_f32(vsubq_f32(vld1q_f32(mp.add(4)), v_mean), v_inv);
                let a2 = vmulq_f32(vsubq_f32(vld1q_f32(mp.add(8)), v_mean), v_inv);
                let a3 = vmulq_f32(vsubq_f32(vld1q_f32(mp.add(12)), v_mean), v_inv);
                vst1q_f32(mp, vfmaq_f32(vld1q_f32(bq), a0, vld1q_f32(wq)));
                vst1q_f32(mp.add(4), vfmaq_f32(vld1q_f32(bq.add(4)), a1, vld1q_f32(wq.add(4))));
                vst1q_f32(mp.add(8), vfmaq_f32(vld1q_f32(bq.add(8)), a2, vld1q_f32(wq.add(8))));
                vst1q_f32(mp.add(12), vfmaq_f32(vld1q_f32(bq.add(12)), a3, vld1q_f32(wq.add(12))));
                mp = mp.add(16);
                wq = wq.add(16);
                bq = bq.add(16);
            }
            for ((v, &wv), &bv) in r[d16..].iter_mut().zip(&w[d16..]).zip(&b[d16..]) {
                *v = (*v - mean) * inv * wv + bv;
            }
        }
        return;
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        wasm::layer_norm_inplace(x, d, inv_d, w, b);
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    vector(#[inline(always)] || {
        // the sums of a row run in order (one dependent chain): 8 rows side by side, so 8 chains at once
        #[inline(always)]
        fn scale(r: &mut [f32], mean: f32, var: f32, w: &[f32], b: &[f32]) {
            let inv = 1.0 / (var + 1e-5).sqrt();
            for ((v, w), b) in r.iter_mut().zip(w).zip(b) {
                *v = (*v - mean) * inv * w + b;
            }
        }
        let mut blocks = x.chunks_exact_mut(8 * d);
        for x in &mut blocks {
            // -0: what `Iterator::sum` starts from
            let (mut mean, mut var) = ([-0f32; 8], [-0f32; 8]);
            {
                let rows: [&[f32]; 8] = core::array::from_fn(|r| &x[r * d..(r + 1) * d]);
                for i in 0..d {
                    for r in 0..8 {
                        mean[r] += rows[r][i];
                    }
                }
                mean.iter_mut().for_each(|m| *m *= inv_d);
                for i in 0..d {
                    for r in 0..8 {
                        let t = rows[r][i] - mean[r];
                        var[r] += t * t;
                    }
                }
            }
            for (r, row) in x.chunks_exact_mut(d).enumerate() {
                scale(row, mean[r], var[r] * inv_d, w, b);
            }
        }
        for r in blocks.into_remainder().chunks_exact_mut(d) {
            let mean = r.iter().sum::<f32>() * inv_d;
            let var = r.iter().map(|v| (v - mean) * (v - mean)).sum::<f32>() * inv_d;
            scale(r, mean, var, w, b);
        }
    });
}

/// Runs `f` (inlined) with this CPU's vector extensions on, so the loops in it that LLVM vectorizes use them (x86-64:
/// AVX / AVX2 / AVX-512, detected at run time). The same operations per value: the same bits.
#[inline(always)]
pub fn vector<R>(f: impl FnOnce() -> R) -> R {
    #[cfg(target_arch = "x86_64")]
    {
        #[target_feature(enable = "avx")]
        fn avx<R>(f: impl FnOnce() -> R) -> R {
            f()
        }
        #[target_feature(enable = "avx2,fma")]
        fn avx2<R>(f: impl FnOnce() -> R) -> R {
            f()
        }
        #[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma")]
        fn avx512<R>(f: impl FnOnce() -> R) -> R {
            f()
        }
        #[allow(unsafe_code)]
        // SAFETY: the level was detected on this CPU (`x86`).
        match x86() {
            X86::Avx512 => return unsafe { avx512(f) },
            X86::Avx2 => return unsafe { avx2(f) },
            X86::Avx => return unsafe { avx(f) },
            X86::Ssse3 | X86::Sse2 => {}
        }
    }
    f()
}

/// x = f(x) for every value, vectorized (`vector`).
#[inline(always)]
pub fn map(x: &mut [f32], f: impl Fn(f32) -> f32) {
    vector(#[inline(always)] || x.iter_mut().for_each(|v| *v = f(*v)));
}

/// log(sum(e^v)) of v with its maximum m (the exponentials vectorized, summed in order).
#[inline(always)]
pub fn log_sum_exp(v: &[f32], m: f32) -> f32 {
    let mut e = vec![0f32; v.len()];
    vector(#[inline(always)] || e.iter_mut().zip(v).for_each(|(e, x)| *e = exp(x - m)));
    m + e.iter().sum::<f32>().ln()
}

/// `log_sum_exp` of every row of n values. The sums run in order, one dependent chain a row: 4 rows side by side.
pub fn log_sum_exps(rows: &[f32], n: usize) -> Vec<f32> {
    crate::prof::prof!("beam: log sum exp");
    let mut e = crate::pool::copy(rows);
    let mut out = Vec::with_capacity(rows.len() / n);
    vector(#[inline(always)] || {
        for (x, e) in rows.chunks(4 * n).zip(e.chunks_mut(4 * n)) {
            let mut max = [f32::MIN; 4];
            for ((x, e), max) in x.chunks_exact(n).zip(e.chunks_exact_mut(n)).zip(&mut max) {
                *max = max_of(x);
                e.iter_mut().zip(x).for_each(|(e, x)| *e = exp(x - *max));
            }
            let mut s = [-0f32; 4];
            if e.len() == 4 * n {
                let r: [&[f32]; 4] = core::array::from_fn(|r| &e[r * n..(r + 1) * n]);
                for i in 0..n {
                    for l in 0..4 {
                        s[l] += r[l][i];
                    }
                }
            } else {
                e.chunks_exact(n).zip(&mut s).for_each(|(e, s)| *s = e.iter().sum());
            }
            out.extend(s.iter().zip(&max).take(x.len() / n).map(|(s, m)| m + s.ln()));
        }
    });
    crate::pool::give(e);
    out
}

/// The largest value (32 lanes: the same in any order).
#[inline(always)]
fn max_of(x: &[f32]) -> f32 {
    let mut m = [f32::MIN; 32];
    let (xs, rest) = x.as_chunks::<32>();
    for c in xs {
        for l in 0..32 {
            m[l] = if c[l] > m[l] { c[l] } else { m[l] };
        }
    }
    m.iter().chain(rest).copied().fold(f32::MIN, f32::max)
}

#[inline(always)]
pub fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + exp(-x))
}

#[inline(always)]
pub fn tanh(x: f32) -> f32 {
    1.0 - 2.0 / (exp(2.0 * x) + 1.0)
}

// ---------------------------------------------------------------------------------------------- integer weights
//
#[path = "pack.rs"]
mod pack;
#[cfg(all(target_arch = "aarch64", feature = "std"))]
#[path = "sme.rs"]
pub mod sme;

// `Quant`: weights as int4 (two per byte, as in the file) or int8 codes with one f32 scale per `group` weights of a row,
// repacked at load into panels of 8 output rows that every integer kernel reads directly:
//
// - a panel is k-major; for every 8 k (int8) it holds 4 vectors of 16 bytes, one per pair of outputs (2p, 2p + 1):
//   [output 2p: k..k+8 | output 2p+1: k..k+8] - the operand layout of `smmla` (i8mm), also used by the `sdot`,
//   plain NEON and wasm kernels;
// - int4: one 16-byte vector per pair for every 16 k: its low nibbles are the 8 k-step at k, its high nibbles the one at
//   k + 8 (two's complement nibbles). The kernels unpack `v << 4` and `v & 0xf0`: the weights times 16 (exact int8), so
//   int4 scales are stored / 16;
// - scales: per panel, per group, 8 f32 (one per output).
//
// Activations are quantized per call to int8 per row and per group (`pack_act`), interleaved the same way in pairs of
// rows, so one 16-byte load is [row 2r: k..k+8 | row 2r+1: k..k+8]. A kernel call computes 2 x 2 output blocks for 1 to
// 4 row pairs x the 4 output pairs of a panel; int32 sums are scaled into f32 at every group end.
//
// The `sdot` path (dotprod without i8mm) has its own panel layout instead (`lay4`, chosen at load): for every 4 k, two
// 16-byte vectors of 4 outputs x those 4 k ([o0: k..k+4 | o1 | o2 | o3], then o4..o7) - the operand of `sdot` by
// element, which multiplies them by 4 k of one activation row (a lane) into the 4 outputs' sums. int4: one vector per
// 4 outputs and 8 k, low nibbles the 4 k at k, high nibbles those at k + 4. Activations: plain int8 rows (`pack_rows`).

/// What multiplies the `sdot` layout, with the same results.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Block {
    /// The `sdot` kernels (portable code elsewhere).
    Sdot,
    /// The matrix unit, and `sdot` for what is too small for it.
    #[cfg(all(target_arch = "aarch64", feature = "std"))]
    Sme2,
    /// `sdot` with something wrong, to test the check of a kernel.
    #[cfg(test)]
    #[allow(dead_code)]
    Fake(Fault),
}

impl Block {
    fn now() -> Block {
        #[cfg(all(target_arch = "aarch64", feature = "std"))]
        if sme::on() {
            return Block::Sme2;
        }
        Block::Sdot
    }
}

/// What a kernel can do wrong.
#[cfg(test)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[allow(dead_code)]
pub enum Fault {
    /// The last bit of one result.
    Wrong,
    /// The same, only in the large products.
    WrongOnThreads,
    Slow,
    Panic,
    Hang,
    Illegal,
}

#[cfg(test)]
impl Fault {
    #[allow(unsafe_code)]
    fn act(self, n: usize, rows: usize, out: &mut [f32]) {
        match self {
            Fault::Wrong if rows == 33 => out[out.len() / 2] = f32::from_bits(out[out.len() / 2].to_bits() ^ 1),
            Fault::WrongOnThreads if n > 500 => out[7] = f32::from_bits(out[7].to_bits() ^ 1),
            // only the timed products, or a test takes minutes
            Fault::Slow if n > 500 => std::thread::sleep(std::time::Duration::from_millis(30)),
            Fault::Panic => panic!("a fault for the test"),
            Fault::Hang => loop {
                std::thread::sleep(std::time::Duration::from_millis(50));
            },
            #[cfg(target_arch = "aarch64")]
            // SAFETY: ends the process, as meant.
            Fault::Illegal => unsafe { core::arch::asm!("udf #0") },
            _ => {}
        }
    }
}

/// How `Quant` multiplies, picked once from the CPU.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[allow(dead_code)] // each target builds only its own paths
pub enum Path {
    /// Weights widened to f32, float micro-kernel (exact; no activation quantization).
    F32,
    /// Portable integer arithmetic (to check accuracy off-device).
    Scalar,
    /// aarch64 without the dot-product extension: smull + sadalp.
    Neon,
    /// aarch64 `sdot` (ARMv8.2 dotprod).
    Dot,
    /// aarch64 `smmla` (ARMv8.6 i8mm).
    Mmla,
    /// wasm SIMD128: widening multiplies (`i16x8.extmul_*_i8x16_s`).
    Wasm,
    /// x86-64 AVX / AVX2 (`vpmaddubsw`), AVX-VNNI or AVX-512 VNNI (`vpdpbusd`): `IntX86`.
    X86,
}

/// Row pairs per `tile` at most.
const RPMAX: usize = 2;

/// Lanes of a 2 x 2 result block (row offset, output offset), the `smmla` order: every pair-layout kernel hands it back.
const MMLA_LANES: [(usize, usize); 4] = [(0, 0), (0, 1), (1, 0), (1, 1)];

impl Path {
    #[cfg(feature = "std")]
    pub fn name(self) -> &'static str {
        match self {
            Path::F32 => "f32",
            Path::Scalar => "scalar",
            Path::Neon => "neon",
            Path::Dot => "sdot",
            Path::Mmla => "i8mm",
            Path::Wasm => "wasm",
            Path::X86 => "x86",
        }
    }
}

/// The integer kernel of this CPU. std builds: TINYASR_KERNEL=f32|scalar|neon|sdot|i8mm|sme2 forces one (for tests;
/// one the CPU lacks is ignored; sme2: `sdot` for what is too small for the matrix unit); INT8_DOT=0 is TINYASR_KERNEL=f32.
pub fn path() -> Path {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    return Path::Wasm;
    #[cfg(all(target_arch = "aarch64", feature = "std"))]
    {
        static P: std::sync::OnceLock<Path> = std::sync::OnceLock::new();
        *P.get_or_init(|| {
            let mmla = std::arch::is_aarch64_feature_detected!("i8mm");
            let dot = std::arch::is_aarch64_feature_detected!("dotprod");
            if std::env::var("INT8_DOT").is_ok_and(|v| v == "0") {
                return Path::F32;
            }
            match std::env::var("TINYASR_KERNEL").as_deref() {
                Ok("f32") => return Path::F32,
                Ok("scalar") => return Path::Scalar,
                Ok("neon") => return Path::Neon,
                Ok("dot" | "sdot") if dot => return Path::Dot,
                Ok("i8mm") if mmla && dot => return Path::Mmla,
                Ok("sme2") if dot && sme::usable() => return Path::Dot,
                _ => {}
            }
            by_features(cfg!(target_vendor = "apple"), mmla, dot)
        })
    }
    #[cfg(all(target_arch = "aarch64", not(feature = "std")))]
    {
        // 0 not known yet, else Path as u8 + 1
        use core::sync::atomic::{AtomicU8, Ordering};
        static P: AtomicU8 = AtomicU8::new(0);
        let v = P.load(Ordering::Relaxed);
        if v != 0 {
            return [Path::F32, Path::Scalar, Path::Neon, Path::Dot, Path::Mmla, Path::Wasm, Path::X86][v as usize - 1];
        }
        let (mmla, dot) = cpu_features();
        let p = by_features(cfg!(target_vendor = "apple"), mmla, dot);
        P.store(p as u8 + 1, Ordering::Relaxed);
        p
    }
    #[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux"), feature = "std"))]
    {
        static P: std::sync::OnceLock<Path> = std::sync::OnceLock::new();
        *P.get_or_init(|| {
            if std::env::var("INT8_DOT").is_ok_and(|v| v == "0") {
                return Path::F32;
            }
            match std::env::var("TINYASR_KERNEL").as_deref() {
                Ok("f32") => Path::F32,
                Ok("scalar") => Path::Scalar,
                _ => Path::Neon,
            }
        })
    }
    #[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux"), not(feature = "std")))]
    return Path::Neon;
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "arm", any(target_os = "android", target_os = "linux")), all(target_arch = "wasm32", target_feature = "simd128"))))]
    {
        // the integer arithmetic of the ARM kernels: x86-64 with SSSE3 by default (its own kernels, the same results),
        // TINYASR_INT8=scalar (portable); TINYASR_INT8=0 or no SSSE3: f32
        #[cfg(feature = "std")]
        {
            static P: std::sync::OnceLock<Path> = std::sync::OnceLock::new();
            *P.get_or_init(|| match std::env::var("TINYASR_INT8").as_deref() {
                Ok("0") => Path::F32,
                Ok("scalar") => Path::Scalar,
                #[cfg(target_arch = "x86_64")]
                _ if x86() >= X86::Ssse3 => Path::X86,
                Ok("1") => Path::Scalar,
                _ => Path::F32,
            })
        }
        #[cfg(not(feature = "std"))]
        {
            #[cfg(target_arch = "x86_64")]
            if x86() >= X86::Ssse3 {
                return Path::X86;
            }
            Path::F32
        }
    }
}

/// The kernel of an aarch64 CPU with these features, unless one is asked for: `sdot` on every Apple chip that has it (A13,
/// M1 and later), whatever else it has. There sdot matches smmla's peak int8 MACs/cycle without row-pair interleaving
/// or m=1 waste, and all of them run the code that is tested on an M1.
#[cfg(target_arch = "aarch64")]
fn by_features(apple: bool, i8mm: bool, dotprod: bool) -> Path {
    match (apple, i8mm, dotprod) {
        (false, true, true) => Path::Mmla,
        (_, _, true) => Path::Dot,
        _ => Path::Neon,
    }
}

/// Whether the CPU has i8mm (with dotprod).
#[cfg(target_arch = "aarch64")]
fn has_i8mm() -> bool {
    #[cfg(feature = "std")]
    return std::arch::is_aarch64_feature_detected!("i8mm") && std::arch::is_aarch64_feature_detected!("dotprod");
    #[cfg(not(feature = "std"))]
    {
        let (mmla, dot) = cpu_features();
        mmla && dot
    }
}

/// (i8mm, dotprod) without std: what the kernel reports (Linux, Android: auxiliary vector), sysctl (Apple), else what
/// the build targets.
#[cfg(all(target_arch = "aarch64", not(feature = "std")))]
#[allow(unsafe_code)]
fn cpu_features() -> (bool, bool) {
    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        unsafe extern "C" {
            fn getauxval(t: core::ffi::c_ulong) -> core::ffi::c_ulong;
        }
        const AT_HWCAP: core::ffi::c_ulong = 16;
        const AT_HWCAP2: core::ffi::c_ulong = 26;
        const HWCAP_ASIMDDP: core::ffi::c_ulong = 1 << 20;
        const HWCAP2_I8MM: core::ffi::c_ulong = 1 << 13;
        // SAFETY: getauxval only reads the auxiliary vector.
        let (h1, h2) = unsafe { (getauxval(AT_HWCAP), getauxval(AT_HWCAP2)) };
        (cfg!(target_feature = "i8mm") || h2 & HWCAP2_I8MM != 0, cfg!(target_feature = "dotprod") || h1 & HWCAP_ASIMDDP != 0)
    }
    #[cfg(target_vendor = "apple")]
    {
        unsafe extern "C" {
            fn sysctlbyname(name: *const core::ffi::c_char, old: *mut core::ffi::c_void, oldlen: *mut usize, new: *const core::ffi::c_void, newlen: usize) -> i32;
        }
        let has = |name: &core::ffi::CStr| {
            let mut v: u32 = 0;
            let mut n = core::mem::size_of::<u32>();
            // SAFETY: v holds n bytes; sysctlbyname writes at most n.
            let r = unsafe { sysctlbyname(name.as_ptr(), &mut v as *mut u32 as *mut core::ffi::c_void, &mut n, core::ptr::null(), 0) };
            r == 0 && v != 0
        };
        (cfg!(target_feature = "i8mm") || has(c"hw.optional.arm.FEAT_I8MM"), cfg!(target_feature = "dotprod") || has(c"hw.optional.arm.FEAT_DotProd"))
    }
    #[cfg(not(any(target_os = "linux", target_os = "android", target_vendor = "apple")))]
    {
        (cfg!(target_feature = "i8mm"), cfg!(target_feature = "dotprod"))
    }
}

/// Integer weights (n x k, PyTorch Linear layout), packed as described above.
pub struct Quant {
    pub n: usize,
    pub k: usize,
    group: usize,
    int4: bool,
    lay: Lay,
    w: Vec<u8>,   // ceil(n / 8) panels of k * 8 (int8) or k * 4 (int4) bytes
    #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
    file: Option<crate::map::Part>, // int4: the rows as in the model file, instead of `w` (`x86_int::unpack`)
    s: Vec<f32>, // ceil(n / 8) panels x k / group groups x 8 scales
}

/// The weight layout, chosen at load for the path that multiplies it.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Lay {
    /// Panels of 8 outputs in pairs (`smmla`, plain NEON, wasm, portable).
    Pair,
    /// Panels of 8 outputs, 4 outputs x 4 k per vector (`sdot` by element; x86-64: 8 outputs x 4 k per ymm).
    Dot4,
}

/// The layout of the path that multiplies on this CPU.
fn layout() -> Lay {
    if matches!(path(), Path::Dot | Path::X86) { Lay::Dot4 } else { Lay::Pair }
}

impl Lay {
    /// Outputs per panel.
    fn width(self) -> usize {
        8
    }
}

/// Where weight (output o of a panel, k index kk) is in the panel: (byte, in the high nibble) - int4: nibbles.
#[inline(always)]
fn place(lay: Lay, int4: bool, o: usize, kk: usize) -> (usize, bool) {
    match (lay, int4) {
        (Lay::Pair, false) => ((o / 2) * 16 + (o % 2) * 8 + (kk / 8) * 64 + kk % 8, false),
        (Lay::Pair, true) => ((o / 2) * 16 + (o % 2) * 8 + (kk / 16) * 64 + kk % 8, (kk / 8) % 2 == 1),
        (Lay::Dot4, false) => ((kk / 4) * 32 + (o / 4) * 16 + (o % 4) * 4 + kk % 4, false),
        (Lay::Dot4, true) => ((kk / 8) * 32 + (o / 4) * 16 + (o % 4) * 4 + kk % 4, (kk / 4) % 2 == 1),
    }
}

/// Activations quantized to int8 per row and per group, rows interleaved in pairs (see above).
struct Act {
    q: Vec<i8>,   // ceil(m / 2) pairs x 2k
    s: Vec<f32>, // pairs x k / group x 4: the scale of each lane of a 2 x 2 block (the row's part of it)
}

impl Quant {
    /// From codes (int8 values, or int4 in -8..=7) and the scale of each (row, group); `group` divides k and is a
    /// multiple of 16.
    pub fn new(n: usize, k: usize, group: usize, int4: bool, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize, usize) -> f32) -> Quant {
        Quant::from_rows(n, k, group, int4, |j, r| r.iter_mut().enumerate().for_each(|(p, v)| *v = code(j, p)), scale)
    }

    /// `new`, the codes a row at a time: `row` writes the k codes of row j.
    pub fn from_rows(n: usize, k: usize, group: usize, int4: bool, row: impl Fn(usize, &mut [i8]), scale: impl Fn(usize, usize) -> f32) -> Quant {
        Quant::rows_with_layout(n, k, group, int4, layout(), row, scale)
    }

    /// `lay`: the layout of the path that will multiply it.
    #[cfg(test)]
    fn with_layout(n: usize, k: usize, group: usize, int4: bool, lay: Lay, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize, usize) -> f32) -> Quant {
        Quant::rows_with_layout(n, k, group, int4, lay, |j, r| r.iter_mut().enumerate().for_each(|(p, v)| *v = code(j, p)), scale)
    }

    fn rows_with_layout(n: usize, k: usize, group: usize, int4: bool, lay: Lay, row: impl Fn(usize, &mut [i8]), scale: impl Fn(usize, usize) -> f32) -> Quant {
        assert!(n > 0 && group > 0 && group % 16 == 0 && k % group == 0);
        let wd = lay.width();
        let pb = k * wd / if int4 { 2 } else { 1 };
        let ng = k / group;
        let np = n.div_ceil(wd);
        let mut w = vec![0u8; np * pb];
        let mut s = crate::pool::zeros(np * ng * wd);
        let mut codes = vec![0i8; k];
        // consecutive codes of a row that stay together, one a byte (`place`)
        fn runs<const N: usize>(lay: Lay, int4: bool, o: usize, codes: &[i8], panel: &mut [u8]) {
            for (i, c) in codes.as_chunks::<N>().0.iter().enumerate() {
                let (b, hi) = place(lay, int4, o, i * N);
                let to: &mut [u8; N] = (&mut panel[b..b + N]).try_into().unwrap();
                if int4 {
                    debug_assert!(c.iter().all(|v| (-8..=7).contains(v)));
                    let sh = if hi { 4 } else { 0 };
                    (0..N).for_each(|l| to[l] |= (c[l] as u8 & 15) << sh);
                } else {
                    *to = c.map(|v| v as u8);
                }
            }
        }
        for j in 0..n {
            let (jp, o) = (j / wd, j % wd);
            row(j, &mut codes);
            let panel = &mut w[jp * pb..(jp + 1) * pb];
            match lay {
                Lay::Pair => runs::<8>(lay, int4, o, &codes, panel),
                Lay::Dot4 => runs::<4>(lay, int4, o, &codes, panel),
            }
            for c in 0..ng {
                s[(jp * ng + c) * wd + o] = scale(j, c) / if int4 { 16.0 } else { 1.0 };
            }
        }
        Quant {
            n,
            k,
            group,
            int4,
            lay,
            w,
            #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
            file: None,
            s,
        }
    }

    /// Whether int4 weights of n outputs can stay in the file (`mapped`): the kernels are the integer ones with AVX2.
    #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
    pub fn maps(n: usize) -> bool {
        n >= 8 && path() == Path::X86 && x86() >= X86::Avx2
    }

    /// `from_rows` for int4 rows left where they are, in the model file (offset by 8, two per byte, low nibble first).
    #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
    pub fn mapped(n: usize, k: usize, group: usize, file: crate::map::Part, scale: impl Fn(usize, usize) -> f32) -> Quant {
        assert!(group > 0 && group % 16 == 0 && k % group == 0 && file.bytes().len() >= n * k / 2 && Quant::maps(n));
        let ng = k / group;
        let mut s = vec![0f32; n.div_ceil(8) * ng * 8];
        for j in 0..n {
            for c in 0..ng {
                s[(j / 8 * ng + c) * 8 + j % 8] = scale(j, c) / 16.0;
            }
        }
        Quant { n, k, group, int4: true, lay: Lay::Dot4, w: Vec::new(), file: Some(file), s }
    }

    fn panel_bytes(&self) -> usize {
        self.k * self.lay.width() / if self.int4 { 2 } else { 1 }
    }

    /// Weight (j, kk) as the kernels see it (int4: times 16) and its scale.
    fn at(&self, j: usize, kk: usize) -> (i8, f32) {
        let wd = self.lay.width();
        let (jp, o) = (j / wd, j % wd);
        let (b, hi) = place(self.lay, self.int4, o, kk);
        let b = self.w[jp * self.panel_bytes() + b];
        let v = if self.int4 { (if hi { b & 0xf0 } else { b << 4 }) as i8 } else { b as i8 };
        (v, self.s[(jp * (self.k / self.group) + kk / self.group) * wd + o])
    }

    /// out (m x n) = a (m x k) * W^T (+ bias).
    fn gemm(&self, a: &[f32], m: usize, bias: Option<&[f32]>) -> Vec<f32> {
        self.gemm_as(a, m, bias, false)
    }

    /// `gemm` with the activations at 16-bit precision, for layers where int8 activations would cost accuracy: every
    /// row x becomes two int8 rows, x ~ (255 hi + lo) * max / 32512 (`quant16`), multiplied by the same integer kernels
    /// (twice the work of `gemm`), and the two products are added. Integer paths only.
    fn gemm_wide(&self, a: &[f32], m: usize, bias: Option<&[f32]>) -> Vec<f32> {
        let n = self.n;
        let two = self.gemm_as(a, 2 * m, None, true);
        let mut out = crate::pool::any(m * n); // every value is written
        for (r, o) in out.chunks_exact_mut(n).enumerate() {
            let (hi, lo) = (&two[2 * r * n..(2 * r + 1) * n], &two[(2 * r + 1) * n..(2 * r + 2) * n]);
            match bias {
                Some(b) => o.iter_mut().zip(hi).zip(lo).zip(b).for_each(|(((o, h), l), b)| *o = h + l + b),
                None => o.iter_mut().zip(hi).zip(lo).for_each(|((o, h), l)| *o = h + l),
            }
        }
        crate::pool::give(two);
        out
    }

    /// `gemm` of m rows; `wide`: they are the m / 2 rows of `a` as (hi, lo) pairs of int8 rows (`gemm_wide`).
    fn gemm_as(&self, a: &[f32], m: usize, bias: Option<&[f32]>, wide: bool) -> Vec<f32> {
        let per = if wide { 2 } else { 1 }; // rows of the product per row of `a`
        assert!(m % per == 0 && a.len() >= m / per * self.k);
        let a = &a[..m / per * self.k];
        let path = path();
        assert!(!wide || !matches!(path, Path::F32 | Path::X86), "16-bit activations: integer kernels only");
        if !matches!(path, Path::F32 | Path::X86) && self.lay == Lay::Dot4 {
            return self.gemm4(a, m, bias, wide);
        }
        let mut out = crate::pool::any(m * self.n); // every value is written (blocks of rows, or groups of columns)
        if path == Path::F32 {
            #[cfg(target_arch = "x86_64")]
            if m <= SMALL && x86() >= X86::Avx2 {
                self.gemm_small(a, m, bias, &mut out);
                return out;
            }
            blocked(a, self, bias, &mut out);
            return out;
        }
        #[cfg(target_arch = "x86_64")]
        if path == Path::X86 {
            self.gemm_x86(a, m, bias, &mut out);
            return out;
        }
        // the pair layout's own kernels (its layout follows the path; the others meet it only in tests)
        #[cfg(target_arch = "aarch64")]
        let path = match path {
            Path::Dot if cfg!(test) && has_i8mm() => Path::Mmla,
            Path::Dot | Path::Neon => {
                crate::pool::give(out);
                return self.gemm4(a, m, bias, wide);
            }
            p => p,
        };
        let (n, k, g) = (self.n, self.k, self.group);
        let pairs = m.div_ceil(2);
        let np = n.div_ceil(8);
        static ZERO_BIAS: [f32; 4096] = [0.0; 4096];
        let zero = if bias.is_some() || np * 8 <= ZERO_BIAS.len() { Vec::new() } else { crate::pool::zeros(np * 8) };
        let bias = bias.unwrap_or(if zero.is_empty() { &ZERO_BIAS[..np * 8] } else { &zero });
        let work = m * n * k;
        let mbp = even(pairs, crate::par::block_rows(2 * pairs, ROWS) / 2);
        let threads = crate::par::threads();
        if threads > 1 && pairs.div_ceil(mbp) < 2 * threads && np >= 2 * threads && work >= crate::par::MIN_WORK {
            // few rows (streaming chunks, decoding): groups of output panels instead, one task each, into their own
            // columns
            let act = if wide { pack_act16(a, m / 2, k, g) } else { pack_act(a, m, k, g) };
            let pg = np.div_ceil(4 * threads);
            let parts = crate::par::map(np.div_ceil(pg), work, |grp| {
                let (jp0, jp1) = (grp * pg, (grp * pg + pg).min(np));
                let w = (jp1 - jp0) * 8;
                let mut o = vec![0f32; m * w];
                self.block(path, &act, 0, pairs, m, jp0, jp1, bias, &mut o, 0, jp0 * 8, w);
                o
            });
            for (grp, o) in parts.iter().enumerate() {
                let j0 = grp * pg * 8;
                let w = o.len() / m;
                let c = w.min(n - j0);
                for r in 0..m {
                    out[r * n + j0..r * n + j0 + c].copy_from_slice(&o[r * w..r * w + c]);
                }
            }
            crate::pool::give_i8(act.q);
            crate::pool::give(act.s);
            if !zero.is_empty() {
                crate::pool::give(zero);
            }
            return out;
        }
        // blocks of row pairs are independent: one task each, which quantizes its own rows
        crate::par::chunks_mut(&mut out, 2 * mbp * n, work, |blk, out| {
            let (p0, r0) = (blk * mbp, 2 * blk * mbp); // first pair, first row of the block
            let rows = out.len() / n;
            let act = if wide { pack_act16(&a[r0 / 2 * k..(r0 + rows) / 2 * k], rows / 2, k, g) } else { pack_act(&a[r0 * k..(r0 + rows) * k], rows, k, g) };
            self.block(path, &act, p0, (p0 + mbp).min(pairs), m, 0, np, bias, out, r0, 0, n);
            crate::pool::give_i8(act.q);
            crate::pool::give(act.s);
        });
        if !zero.is_empty() {
            crate::pool::give(zero);
        }
        out
    }

    /// The f32 product for few rows, the weights widened in registers (x86-64 AVX2 / AVX-512): groups of output panels,
    /// one task each, into their own columns. The same bits as `blocked`.
    #[cfg(target_arch = "x86_64")]
    fn gemm_small(&self, a: &[f32], m: usize, bias: Option<&[f32]>, out: &mut [f32]) {
        let (n, k) = (self.n, self.k);
        let np = n.div_ceil(8);
        // bias per output, padded to whole pairs of panels
        let mut init = vec![0f32; np.div_ceil(2) * 16];
        if let Some(b) = bias {
            init[..n].copy_from_slice(&b[..n]);
        }
        const PG: usize = 8; // panels per task (even)
        let lvl = x86();
        let cols = crate::par::map(np.div_ceil(PG), m * n * k, |grp| {
            let (jp0, jp1) = (grp * PG, (grp * PG + PG).min(np));
            let w = (jp1 - jp0).div_ceil(2) * 16;
            let mut o = vec![0f32; m * w];
            #[allow(unsafe_code)]
            // SAFETY: the level was detected on this CPU (`x86`).
            unsafe {
                if lvl == X86::Avx512 {
                    x86::quant_avx512(self, a, m, &init, jp0, jp1, &mut o, w)
                } else {
                    x86::quant_avx2(self, a, m, &init, jp0, jp1, &mut o, w)
                }
            }
            o
        });
        for (grp, o) in cols.iter().enumerate() {
            let j0 = grp * PG * 8;
            let w = o.len() / m;
            let c = w.min(n - j0);
            for r in 0..m {
                out[r * n + j0..r * n + j0 + c].copy_from_slice(&o[r * w..r * w + c]);
            }
        }
    }

    /// The integer product on x86-64 (`IntX86`): blocks of rows (each quantizes its own), or for few rows groups of
    /// output panels, one task each. The results of `tile_scalar` (exact integer sums, then the same float steps).
    #[cfg(target_arch = "x86_64")]
    fn gemm_x86(&self, a: &[f32], m: usize, bias: Option<&[f32]>, out: &mut [f32]) {
        crate::prof::prof!("mul: int");
        let (n, k, g) = (self.n, self.k, self.group);
        let np = n.div_ceil(8);
        let mut init = vec![0f32; np * 8];
        if let Some(b) = bias {
            init[..n].copy_from_slice(&b[..n]);
        }
        let work = m * n * k;
        let kern = int_x86();
        // rows per cache block, evened out so that the last one is not a few rows
        const MBX: usize = 36;
        #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
        const MBX_FILE: usize = 108; // every block unpacks the panels again
        #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
        let mbx = if self.file.is_some() { MBX_FILE } else { MBX };
        #[cfg(not(all(feature = "std", target_arch = "x86_64", any(windows, unix))))]
        let mbx = MBX;
        let mb = crate::par::block_rows(m, mbx);
        let mb = m.div_ceil(m.div_ceil(mb).max(1)).max(1);
        let threads = crate::par::threads();
        if threads > 1 && m.div_ceil(mb) < 2 * threads && np >= 2 * threads && work >= crate::par::MIN_WORK {
            let act = x86_int::Act::new(kern, self.int4, a, m, k, g);
            let pg = np.div_ceil(4 * threads);
            assert!(out.len() >= m * n);
            // every task writes its own columns of out
            struct Out(*mut f32);
            // SAFETY: the tasks write disjoint columns, and out outlives them (`map` returns when all are done).
            #[allow(unsafe_code)]
            unsafe impl Sync for Out {}
            let o = Out(out.as_mut_ptr());
            crate::par::map(np.div_ceil(pg), work, |grp| {
                let (jp0, jp1) = (grp * pg, (grp * pg + pg).min(np));
                let o = &o;
                // SAFETY: columns jp0 * 8.. (up to n) of the m rows of out (asserted), this task's alone.
                #[allow(unsafe_code)]
                unsafe { x86_int::int_raw(kern, self, &act, &init, jp0, jp1, ((jp1 - jp0) * 8).min(n - jp0 * 8), o.0.add(jp0 * 8), n) }
            });
            act.give();
            return;
        }
        crate::par::chunks_mut(out, mb * n, work, |blk, out| {
            let (r0, rows) = (blk * mb, out.len() / n);
            let act = x86_int::Act::new(kern, self.int4, &a[r0 * k..(r0 + rows) * k], rows, k, g);
            x86_int::int(kern, self, &act, &init, 0, np, n, out, n);
            act.give();
        });
    }

    /// Row pairs p0..p1 x output panels jp0..jp1 into `out` (row r, column j at (r - r0) * stride + j - c0). `act`
    /// holds the rows from pair p0 on; `m`: all rows of the product.
    #[allow(clippy::too_many_arguments)]
    #[inline(never)]
    fn block(&self, path: Path, act: &Act, p0: usize, p1: usize, m: usize, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], r0: usize, c0: usize, stride: usize) {
        let (n, k, g) = (self.n, self.k, self.group);
        let ng = k / g;
        let pb = self.panel_bytes();
        #[cfg(target_arch = "aarch64")]
        if path == Path::Mmla {
            return self.block_mm(act, (2 * p1).min(m) - 2 * p0, jp0, jp1, bias, &mut out[(2 * p0 - r0) * stride..], c0, stride);
        }
        for jp in jp0..jp1 {
            let w = &self.w[jp * pb..(jp + 1) * pb];
            let sw = &self.s[jp * ng * 8..(jp + 1) * ng * 8];
            let j0 = jp * 8;
            let mut p = p0;
            while p < p1 {
                let rp = RPMAX.min(p1 - p);
                let (a, sa) = (&act.q[(p - p0) * 2 * k..(p - p0 + rp) * 2 * k], &act.s[(p - p0) * ng * 4..(p - p0 + rp) * ng * 4]);
                let mut t = [[[0f32; 4]; 4]; RPMAX];
                tile(path, rp, self.int4, a, sa, w, sw, k, g, &mut t);
                for (r, t) in t.iter().enumerate().take(rp) {
                    let rr = 2 * (p + r);
                    if rr + 2 <= m && j0 + 8 <= n {
                        // whole block: row rr is lanes 0, 1 of every pair, row rr + 1 lanes 2, 3
                        let b = &bias[j0..j0 + 8];
                        #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
                        #[allow(unsafe_code)]
                        {
                            use core::arch::wasm32::*;
                            let o0 = (rr - r0) * stride + j0 - c0;
                            assert!(o0 + stride + 8 <= out.len());
                            // SAFETY: simd128 is enabled; t holds 4x4 floats, b holds 8, out bounds asserted.
                            unsafe {
                                let t0 = v128_load(t[0].as_ptr() as *const v128);
                                let t1 = v128_load(t[1].as_ptr() as *const v128);
                                let t2 = v128_load(t[2].as_ptr() as *const v128);
                                let t3 = v128_load(t[3].as_ptr() as *const v128);
                                let b0 = v128_load(b.as_ptr() as *const v128);
                                let b1 = v128_load(b.as_ptr().add(4) as *const v128);
                                let op = out.as_mut_ptr().add(o0);
                                v128_store(op as *mut v128, f32x4_add(i64x2_shuffle::<0, 2>(t0, t1), b0));
                                v128_store(op.add(4) as *mut v128, f32x4_add(i64x2_shuffle::<0, 2>(t2, t3), b1));
                                v128_store(op.add(stride) as *mut v128, f32x4_add(i64x2_shuffle::<1, 3>(t0, t1), b0));
                                v128_store(op.add(stride + 4) as *mut v128, f32x4_add(i64x2_shuffle::<1, 3>(t2, t3), b1));
                            }
                        }
                        #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128")))]
                        for h in 0..2 {
                            let o0 = (rr + h - r0) * stride + j0 - c0;
                            let o = &mut out[o0..o0 + 8];
                            for pp in 0..4 {
                                o[2 * pp] = t[pp][2 * h] + b[2 * pp];
                                o[2 * pp + 1] = t[pp][2 * h + 1] + b[2 * pp + 1];
                            }
                        }
                        continue;
                    }
                    for (pp, t) in t.iter().enumerate() {
                        for (lane, &(ri, oi)) in MMLA_LANES.iter().enumerate() {
                            let (row, o) = (rr + ri, j0 + 2 * pp + oi);
                            if row < m && o < n {
                                out[(row - r0) * stride + o - c0] = t[lane] + bias[o];
                            }
                        }
                    }
                }
                p += rp;
            }
        }
    }
}

/// Rows per cache block on ARM: every block unpacks each int4 panel once, and streams the weights once.
const ROWS: usize = 64;

/// The size of blocks of at most `max` of `n` rows, evened out so that the last one is not a few rows.
fn even(n: usize, max: usize) -> usize {
    n.div_ceil(n.div_ceil(max).max(1)).max(1)
}

impl Quant {
    /// `gemm` by single rows (the `sdot` layout; plain NEON on aarch64): blocks of rows (or, few rows, groups of output
    /// panels), one task each.
    #[inline(never)]
    fn gemm4(&self, a: &[f32], m: usize, bias: Option<&[f32]>, wide: bool) -> Vec<f32> {
        self.gemm4_on(Block::now(), a, m, bias, wide)
    }

    /// `gemm4` on a kernel given.
    pub fn gemm4_on(&self, block: Block, a: &[f32], m: usize, bias: Option<&[f32]>, wide: bool) -> Vec<f32> {
        let (n, k, g) = (self.n, self.k, self.group);
        let np = n.div_ceil(8);
        static ZERO_BIAS: [f32; 4096] = [0.0; 4096];
        let zero = if bias.is_some() || np * 8 <= ZERO_BIAS.len() { Vec::new() } else { crate::pool::zeros(np * 8) };
        let bias = bias.unwrap_or(if zero.is_empty() { &ZERO_BIAS[..np * 8] } else { &zero });
        let mut out = crate::pool::any(m * n); // every value is written
        let work = m * n * k;
        // whole pairs for `wide`; the matrix unit's tiles are 32 or 16 rows
        let mb = if block == Block::Sdot { even(m, crate::par::block_rows(m, ROWS)).next_multiple_of(2) } else { crate::par::block_rows(m, 32) };
        let threads = crate::par::threads();
        if threads > 1 && m.div_ceil(mb) < 2 * threads && np >= 2 * threads && work >= crate::par::MIN_WORK {
            let (q, sa) = if wide { pack_rows16(a, m / 2, k, g) } else { pack_rows(a, m, k, g) };
            let pg = np.div_ceil(4 * threads);
            let parts = crate::par::map(np.div_ceil(pg), work, |grp| {
                let (jp0, jp1) = (grp * pg, (grp * pg + pg).min(np));
                let w = (jp1 - jp0) * 8;
                let mut o = vec![0f32; m * w];
                self.block4(block, &q, &sa, m, jp0, jp1, bias, &mut o, jp0 * 8, w);
                o
            });
            for (grp, o) in parts.iter().enumerate() {
                let j0 = grp * pg * 8;
                let w = o.len() / m;
                let c = w.min(n - j0);
                for r in 0..m {
                    out[r * n + j0..r * n + j0 + c].copy_from_slice(&o[r * w..r * w + c]);
                }
            }
            crate::pool::give_i8(q);
            crate::pool::give(sa);
            if !zero.is_empty() {
                crate::pool::give(zero);
            }
            return out;
        }
        crate::par::chunks_mut(&mut out, mb * n, work, |blk, out| {
            let (r0, rows) = (blk * mb, out.len() / n);
            let (q, sa) = if wide { pack_rows16(&a[r0 / 2 * k..(r0 + rows) / 2 * k], rows / 2, k, g) } else { pack_rows(&a[r0 * k..(r0 + rows) * k], rows, k, g) };
            self.block4(block, &q, &sa, rows, 0, np, bias, out, 0, n);
            crate::pool::give_i8(q);
            crate::pool::give(sa);
        });
        if !zero.is_empty() {
            crate::pool::give(zero);
        }
        out
    }

    /// `rows` activation rows (`q`, `sa`) x output panels jp0..jp1 into `out` (row r, column j at r * stride + j - c0).
    #[allow(clippy::too_many_arguments)]
    pub fn block4(&self, block: Block, q: &[i8], sa: &[f32], rows: usize, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], c0: usize, stride: usize) {
        #[cfg(all(target_arch = "aarch64", feature = "std"))]
        if block == Block::Sme2 && sme::block4(self, q, sa, rows, jp0, jp1, bias, out, c0, stride) {
            return;
        }
        self.block4_neon(q, sa, rows, jp0, jp1, bias, out, c0, stride);
        #[cfg(not(any(all(target_arch = "aarch64", feature = "std"), test)))]
        let _ = block;
        #[cfg(test)]
        if let Block::Fake(fault) = block {
            fault.act(self.n, rows, out);
        }
    }

    /// `block4` on the `sdot` kernels, for the pair layout on the plain NEON ones (portable elsewhere).
    #[allow(clippy::too_many_arguments)]
    #[inline(never)]
    fn block4_neon(&self, q: &[i8], sa: &[f32], rows: usize, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], c0: usize, stride: usize) {
        let (k, g) = (self.k, self.group);
        let ng = k / g;
        assert!(q.len() >= rows * k && sa.len() >= rows * ng && g % 16 == 0 && k % g == 0 && k > 0);
        #[cfg(target_arch = "aarch64")]
        #[allow(unsafe_code)]
        {
            // for more than two tiles of rows an int4 panel is unpacked once, into the L1 cache (the plain kernels: any panel)
            let once = self.lay == Lay::Pair || self.int4 && rows > 2 * neon::ROWS4;
            let mut u = if once { crate::pool::any_i8(k * 8) } else { Vec::new() };
            self.panels(rows, rows <= neon::TWO && self.lay == Lay::Dot4, jp0, jp1, bias, out, c0, stride, |w, sw, b, two, op, st| {
                let (q, sa, w, sw, b) = (q.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), b.as_ptr());
                // SAFETY: rows of k codes in q and of ng scales in sa (asserted); the panels, their scales, bias and rows of
                // out as `panels` promises. The `sdot` layout is built only on a CPU with dotprod (`layout`; tests ask).
                unsafe {
                    match (self.lay, self.int4) {
                        (Lay::Dot4, true) if once => {
                            neon::unpack::<2>(w, k, &mut u);
                            neon::panel4::<false>(q, sa, rows, u.as_ptr() as *const u8, sw, two, k, ng, g, b, op, st);
                        }
                        (Lay::Dot4, true) => neon::panel4::<true>(q, sa, rows, w, sw, two, k, ng, g, b, op, st),
                        (Lay::Dot4, false) => neon::panel4::<false>(q, sa, rows, w, sw, two, k, ng, g, b, op, st),
                        (Lay::Pair, true) => neon::panel::<true>(q, sa, rows, w, sw, &mut u, k, ng, g, b, op, st),
                        (Lay::Pair, false) => neon::panel::<false>(q, sa, rows, w, sw, &mut u, k, ng, g, b, op, st),
                    }
                }
            });
            crate::pool::give_i8(u);
        }
        #[cfg(not(target_arch = "aarch64"))]
        for jp in jp0..jp1 {
            let pb = self.panel_bytes();
            let w = &self.w[jp * pb..(jp + 1) * pb];
            let sw = &self.s[jp * ng * 8..(jp + 1) * ng * 8];
            let j0 = jp * 8;
            let cols = 8.min(self.n - j0);
            let mut r = 0;
            while r < rows {
                let rr = 4.min(rows - r);
                let mut t = [[0f32; 8]; 4];
                tile4(rr, self.int4, &q[r * k..(r + rr) * k], &sa[r * ng..(r + rr) * ng], w, sw, k, g, &mut t);
                for (i, t) in t.iter().enumerate().take(rr) {
                    let o = (r + i) * stride + j0 - c0;
                    for l in 0..cols {
                        out[o + l] = t[l] + bias[j0 + l];
                    }
                }
                r += rr;
            }
        }
    }

    /// `rows` rows (in pairs, `act`) x output panels jp0..jp1 on the `smmla` kernels, into `out` as `block4`.
    #[cfg(target_arch = "aarch64")]
    #[allow(clippy::too_many_arguments)]
    fn block_mm(&self, act: &Act, rows: usize, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], c0: usize, stride: usize) {
        let (k, g, ng, pairs) = (self.k, self.group, self.k / self.group, rows.div_ceil(2));
        assert!(act.q.len() >= pairs * 2 * k && act.s.len() >= pairs * ng * 4 && g % 16 == 0 && k % g == 0 && k > 0 && self.lay == Lay::Pair);
        let once = self.int4 && pairs > 2 * neon::PAIRS; // as in `block4_neon`
        let mut u = if once { crate::pool::any_i8(k * 8) } else { Vec::new() };
        #[allow(unsafe_code)]
        self.panels(rows, rows == 2, jp0, jp1, bias, out, c0, stride, |w, sw, b, two, op, st| {
            let (q, sa, w, sw, b) = (act.q.as_ptr(), act.s.as_ptr(), w.as_ptr(), sw.as_ptr(), b.as_ptr());
            // SAFETY: the path was picked for this CPU's features (`path`); `pairs` row pairs of 2k codes and of ng x 4
            // scales in act (asserted); the panels, their scales, bias and rows of out as `panels` promises.
            unsafe {
                if once {
                    neon::unpack::<4>(w, k, &mut u);
                    neon::panel_mm::<false>(q, sa, rows, u.as_ptr() as *const u8, sw, two, k, ng, g, b, op, st);
                } else if self.int4 {
                    neon::panel_mm::<true>(q, sa, rows, w, sw, two, k, ng, g, b, op, st);
                } else {
                    neon::panel_mm::<false>(q, sa, rows, w, sw, two, k, ng, g, b, op, st);
                }
            }
        });
        crate::pool::give_i8(u);
    }

    /// Calls `go` for every output panel of jp0..jp1, or with `pairs` for two at a time: their weights, scales and 8
    /// (16) bias values, whether they are two, and where the `rows` rows of 8 (16) results go, how far apart. The last,
    /// narrower panel goes through a buffer.
    #[cfg(target_arch = "aarch64")]
    #[allow(clippy::too_many_arguments)]
    fn panels(&self, rows: usize, pairs: bool, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], c0: usize, stride: usize, mut go: impl FnMut(&[u8], &[f32], &[f32], bool, *mut f32, usize)) {
        let (n, ng, pb) = (self.n, self.k / self.group, self.panel_bytes());
        if rows == 0 {
            return;
        }
        let mut jp = jp0;
        while jp < jp1 {
            let j0 = jp * 8;
            let two = pairs && jp + 2 <= jp1 && j0 + 16 <= n;
            let np = if two { 2 } else { 1 };
            let (w, sw) = (&self.w[jp * pb..(jp + np) * pb], &self.s[jp * ng * 8..(jp + np) * ng * 8]);
            if rows > neon::ROWS4 && cfg!(not(target_vendor = "apple")) {
                neon::fetch(&self.w[(jp + np) * pb..((jp + np) * pb + pb.min(2048)).min(self.w.len())]);
            }
            if j0 + 8 * np <= n {
                let o = &mut out[j0 - c0..];
                assert!(o.len() >= (rows - 1) * stride + 8 * np);
                go(w, sw, &bias[j0..j0 + 8 * np], two, o.as_mut_ptr(), stride);
            } else {
                let cols = n - j0;
                let mut b = [0f32; 8];
                b[..cols].copy_from_slice(&bias[j0..n]);
                let mut part = crate::pool::any(rows * 8);
                go(w, sw, &b, false, part.as_mut_ptr(), 8);
                for (r, p) in part.chunks_exact(8).enumerate() {
                    out[r * stride + j0 - c0..r * stride + n - c0].copy_from_slice(&p[..cols]);
                }
                crate::pool::give(part);
            }
            jp += np;
        }
    }
}

/// `rr` (1..=4) activation rows x one panel (8 outputs) in the `sdot` layout -> t[row][output], portable (the layout
/// is built only for the aarch64 `sdot` path, which has its own loop: `neon::panel4`; this keeps other targets compiling).
#[cfg(not(target_arch = "aarch64"))]
#[allow(clippy::too_many_arguments)]
fn tile4(rr: usize, int4: bool, a: &[i8], sa: &[f32], w: &[u8], sw: &[f32], k: usize, g: usize, t: &mut [[f32; 8]; 4]) {
    let ng = k / g;
    assert!((1..=4).contains(&rr) && a.len() >= rr * k && sa.len() >= rr * ng);
    assert!(w.len() >= k * if int4 { 4 } else { 8 } && sw.len() >= ng * 8 && g % 16 == 0 && k % g == 0);
    for r in 0..rr {
        for o in 0..8 {
            let mut f = 0f32;
            for c in 0..ng {
                let mut d = 0i32;
                for kk in c * g..(c + 1) * g {
                    let (b, hi) = place(Lay::Dot4, int4, o, kk);
                    let v = if int4 { (if hi { w[b] & 0xf0 } else { w[b] << 4 }) as i8 } else { w[b] as i8 };
                    d += a[r * k + kk] as i32 * v as i32;
                }
                f += d as f32 * (sw[c * 8 + o] * sa[r * ng + c]);
            }
            t[r][o] = f;
        }
    }
}

/// Of every group of `g` values of x: 127 / the largest in size (0 if all are 0) to `inv`, that largest / 127 to `s`. Before any
/// of a row is turned to int8, as each code waits for its group's: a CPU then sees no further than the next group.
fn scales(x: &[f32], g: usize, inv: &mut [f32], s: &mut [f32]) {
    let done = if cfg!(target_arch = "aarch64") && g % 16 == 0 { s.len().min(x.len() / g) / 4 * 4 } else { 0 };
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    if done > 0 {
        use core::arch::aarch64::*;
        for ((x, inv), s) in x.chunks_exact(4 * g).zip(inv.as_chunks_mut::<4>().0).zip(s.as_chunks_mut::<4>().0) {
            // SAFETY: NEON is mandatory on aarch64; 4 groups of whole 16 values, 4 places each in inv and s.
            unsafe {
                let m: [float32x4_t; 4] = core::array::from_fn(|c| {
                    let mut m = [vdupq_n_f32(0.0); 4];
                    for x in x[c * g..(c + 1) * g].as_chunks::<16>().0 {
                        for l in 0..4 {
                            m[l] = vmaxnmq_f32(m[l], vabsq_f32(vld1q_f32(x.as_ptr().add(4 * l))));
                        }
                    }
                    vmaxnmq_f32(vmaxnmq_f32(m[0], m[1]), vmaxnmq_f32(m[2], m[3]))
                });
                let max = vpmaxnmq_f32(vpmaxnmq_f32(m[0], m[1]), vpmaxnmq_f32(m[2], m[3]));
                let top = vdupq_n_f32(127.0);
                let some = vreinterpretq_u32_f32(vdivq_f32(top, max));
                vst1q_f32(inv.as_mut_ptr(), vreinterpretq_f32_u32(vandq_u32(some, vcgtzq_f32(max))));
                vst1q_f32(s.as_mut_ptr(), vdivq_f32(max, top));
            }
        }
    }
    for ((x, inv), s) in x.chunks_exact(g).zip(inv).zip(s).skip(done) {
        let max = absmax(x);
        *inv = if max > 0.0 { 127.0 / max } else { 0.0 };
        *s = max / 127.0;
    }
}

/// Rows of `a` (k each) -> int8 per `g` values, interleaved in row pairs; lane scales in the order of the kernel's
/// 2 x 2 blocks (MMLA_LANES).
fn pack_act(a: &[f32], m: usize, k: usize, g: usize) -> Act {
    let pairs = m.div_ceil(2);
    let ng = k / g;
    let mut q = if m % 2 == 0 { crate::pool::any_i8(pairs * 2 * k) } else { crate::pool::zeros_i8(pairs * 2 * k) };
    let mut s = if m % 2 == 0 { crate::pool::any(pairs * ng * 4) } else { crate::pool::zeros(pairs * ng * 4) };
    // of both rows: 127 / the group's largest, the group's scale
    let (mut inv, mut sc) = (crate::pool::any(2 * ng), crate::pool::any(2 * ng));
    for p in 0..pairs {
        let r0 = 2 * p;
        let dst = &mut q[p * 2 * k..(p + 1) * 2 * k];
        scales(&a[r0 * k..m.min(r0 + 2) * k], g, &mut inv, &mut sc);
        if r0 + 1 < m {
            let r1 = r0 + 1;
            for c in 0..ng {
                let x0 = &a[r0 * k + c * g..r0 * k + (c + 1) * g];
                let x1 = &a[r1 * k + c * g..r1 * k + (c + 1) * g];
                let (inv0, inv1) = (inv[c], inv[ng + c]);
                #[cfg(target_arch = "aarch64")]
                quant_pair(x0, inv0, x1, inv1, &mut dst[c * g * 2..(c + 1) * g * 2]);
                #[cfg(not(target_arch = "aarch64"))]
                for st in 0..g / 8 {
                    let o = (c * g / 8 + st) * 16;
                    let (d0, d1) = dst[o..o + 16].split_at_mut(8);
                    quant8(&x0[st * 8..st * 8 + 8], inv0, d0);
                    quant8(&x1[st * 8..st * 8 + 8], inv1, d1);
                }
                let sv = &mut s[(p * ng + c) * 4..(p * ng + c + 1) * 4];
                let (s0, s1) = (sc[c], sc[ng + c]);
                sv[0] = s0;
                sv[1] = s0;
                sv[2] = s1;
                sv[3] = s1;
            }
        } else {
            for c in 0..ng {
                let x = &a[r0 * k + c * g..r0 * k + (c + 1) * g];
                for st in 0..g / 8 {
                    let o = (c * g / 8 + st) * 16;
                    quant8(&x[st * 8..st * 8 + 8], inv[c], &mut dst[o..o + 8]);
                }
                let sv = &mut s[(p * ng + c) * 4..(p * ng + c + 1) * 4];
                sv[0] = sc[c];
                sv[1] = sc[c];
            }
        }
    }
    crate::pool::give(inv);
    crate::pool::give(sc);
    Act { q, s }
}

/// Rows of `a` (k each) -> plain int8 rows (m x k) and one scale per row and group (m x k / g): the `sdot` path's
/// activations, quantized exactly as `pack_act` does.
pub fn pack_rows(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {
    let ng = k / g;
    let mut q = crate::pool::any_i8(m * k);
    let mut s = crate::pool::any(m * ng);
    let mut inv = crate::pool::any(ng);
    for r in 0..m {
        scales(&a[r * k..(r + 1) * k], g, &mut inv, &mut s[r * ng..(r + 1) * ng]);
        for (c, &inv) in inv.iter().enumerate() {
            let x = &a[r * k + c * g..r * k + (c + 1) * g];
            #[cfg(target_arch = "aarch64")]
            quant_row(x, inv, &mut q[r * k + c * g..r * k + (c + 1) * g]);
            #[cfg(not(target_arch = "aarch64"))]
            for st in 0..g / 8 {
                let o = r * k + c * g + st * 8;
                quant8(&x[st * 8..st * 8 + 8], inv, &mut q[o..o + 8]);
            }
        }
    }
    crate::pool::give(inv);
    (q, s)
}

/// 4 x 4 values, each vector times its `inv`, rounded half away from zero, to int8. At most 127 in size, so the low bytes are
/// the codes (in a group under 1e-36 `inv` is infinite: whatever they are, times its scale they are nothing).
#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn codes(x: four::V<4>, inv: four::V<4>) -> core::arch::aarch64::int8x16_t {
    use core::arch::aarch64::*;
    // SAFETY: NEON is mandatory on aarch64.
    unsafe {
        let half = |l: usize| vreinterpretq_s16_s32(vcvtaq_s32_f32(vmulq_f32(x[l], inv[l])));
        vuzp1q_s8(vreinterpretq_s8_s16(vuzp1q_s16(half(0), half(1))), vreinterpretq_s8_s16(vuzp1q_s16(half(2), half(3))))
    }
}

/// A group of one row as int8.
#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn quant_row(x: &[f32], inv: f32, out: &mut [i8]) {
    use core::arch::aarch64::*;
    assert!(x.len() == out.len());
    for (x, out) in x.as_chunks::<16>().0.iter().zip(out.as_chunks_mut::<16>().0) {
        // SAFETY: NEON is mandatory on aarch64; x and out are 16 values.
        unsafe { vst1q_s8(out.as_mut_ptr(), codes(four::each(|l| vld1q_f32(x.as_ptr().add(4 * l))), [vdupq_n_f32(inv); 4])) };
    }
}

/// A group of two rows as int8, 8 of the one and 8 of the other in turn.
#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn quant_pair(x0: &[f32], inv0: f32, x1: &[f32], inv1: f32, out: &mut [i8]) {
    use core::arch::aarch64::*;
    assert!(x0.len() == x1.len() && out.len() == 2 * x0.len());
    for ((x0, x1), out) in x0.as_chunks::<8>().0.iter().zip(x1.as_chunks::<8>().0).zip(out.as_chunks_mut::<16>().0) {
        // SAFETY: NEON is mandatory on aarch64; x0 and x1 are 8 values, out is 16.
        unsafe {
            let x = [vld1q_f32(x0.as_ptr()), vld1q_f32(x0.as_ptr().add(4)), vld1q_f32(x1.as_ptr()), vld1q_f32(x1.as_ptr().add(4))];
            let (v0, v1) = (vdupq_n_f32(inv0), vdupq_n_f32(inv1));
            vst1q_s8(out.as_mut_ptr(), codes(x, [v0, v0, v1, v1]));
        }
    }
}

/// `pack_act` at 16-bit precision: row r of `a` becomes the pair (hi, lo) of int8 rows (`quant16`), their lane scales
/// 255 s and s with s = max / 32512.
fn pack_act16(a: &[f32], m: usize, k: usize, g: usize) -> Act {
    let ng = k / g;
    let mut q = crate::pool::any_i8(m * 2 * k);
    let mut s = crate::pool::any(m * ng * 4);
    for r in 0..m {
        let dst = &mut q[r * 2 * k..(r + 1) * 2 * k];
        for c in 0..ng {
            let x = &a[r * k + c * g..r * k + (c + 1) * g];
            let max = absmax(x);
            let inv = if max > 0.0 { W16 / max } else { 0.0 };
            for st in 0..g / 8 {
                let o = (c * g / 8 + st) * 16;
                let (hi, lo) = dst[o..o + 16].split_at_mut(8);
                quant16(&x[st * 8..st * 8 + 8], inv, hi, lo);
            }
            let sv = &mut s[(r * ng + c) * 4..(r * ng + c + 1) * 4];
            for (l, &(ri, _)) in MMLA_LANES.iter().enumerate() {
                sv[l] = max / W16 * if ri == 0 { 255.0 } else { 1.0 };
            }
        }
    }
    Act { q, s }
}

/// `pack_rows` at 16-bit precision: row r of `a` becomes rows 2r (hi) and 2r + 1 (lo), as `pack_act16`.
fn pack_rows16(a: &[f32], m: usize, k: usize, g: usize) -> (Vec<i8>, Vec<f32>) {
    let ng = k / g;
    let mut q = crate::pool::any_i8(2 * m * k);
    let mut s = crate::pool::any(2 * m * ng);
    for r in 0..m {
        let (hi, lo) = q[2 * r * k..(2 * r + 2) * k].split_at_mut(k);
        for c in 0..ng {
            let x = &a[r * k + c * g..r * k + (c + 1) * g];
            let max = absmax(x);
            let inv = if max > 0.0 { W16 / max } else { 0.0 };
            for st in 0..g / 8 {
                let o = c * g + st * 8;
                quant16(&x[st * 8..st * 8 + 8], inv, &mut hi[o..o + 8], &mut lo[o..o + 8]);
            }
            s[2 * r * ng + c] = 255.0 * max / W16;
            s[(2 * r + 1) * ng + c] = max / W16;
        }
    }
    (q, s)
}

/// The largest 16-bit activation code: 127 * 255 + 127 (two digits in -127..=127, base 255).
const W16: f32 = 32512.0;

/// 8 values times `inv` (at most 32512 in size) as v ~ 255 hi + lo, both in -127..=127 (so every integer kernel takes
/// them as it takes `quant8`'s): hi = round(v / 255), lo = round(v - 255 hi).
#[inline(always)]
fn quant16(x: &[f32], inv: f32, hi: &mut [i8], lo: &mut [i8]) {
    assert!(x.len() >= 8 && hi.len() >= 8 && lo.len() >= 8);
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; x, hi and lo hold 8 values (asserted).
    unsafe {
        use core::arch::aarch64::*;
        let (iv, b, ib, lim) = (vdupq_n_f32(inv), vdupq_n_f32(255.0), vdupq_n_f32(1.0 / 255.0), vdupq_n_s32(127));
        let mut h = [vdupq_n_s32(0); 2];
        let mut l = [vdupq_n_s32(0); 2];
        for i in 0..2 {
            let v = vmulq_f32(vld1q_f32(x.as_ptr().add(4 * i)), iv);
            let hv = vcvtaq_s32_f32(vmulq_f32(v, ib));
            let lv = vcvtaq_s32_f32(vfmsq_f32(v, vcvtq_f32_s32(hv), b));
            h[i] = hv;
            l[i] = vmaxq_s32(vminq_s32(lv, lim), vnegq_s32(lim));
        }
        vst1_s8(hi.as_mut_ptr(), vqmovn_s16(vcombine_s16(vqmovn_s32(h[0]), vqmovn_s32(h[1]))));
        vst1_s8(lo.as_mut_ptr(), vqmovn_s16(vcombine_s16(vqmovn_s32(l[0]), vqmovn_s32(l[1]))));
    }
    #[cfg(not(target_arch = "aarch64"))]
    for i in 0..8 {
        let v = x[i] * inv;
        let h = (v * (1.0 / 255.0)).round();
        hi[i] = h as i8;
        lo[i] = (v - 255.0 * h).round().clamp(-127.0, 127.0) as i8;
    }
}

#[inline(always)]
fn absmax(x: &[f32]) -> f32 {
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; chunks_exact(16) and chunks_exact(8) guarantee valid slices.
    unsafe {
        use core::arch::aarch64::*;
        let mut m0 = vdupq_n_f32(0.0);
        let mut m1 = vdupq_n_f32(0.0);
        let mut m2 = vdupq_n_f32(0.0);
        let mut m3 = vdupq_n_f32(0.0);
        let mut it = x.chunks_exact(16);
        for c in &mut it {
            let p = c.as_ptr();
            m0 = vmaxnmq_f32(m0, vabsq_f32(vld1q_f32(p)));
            m1 = vmaxnmq_f32(m1, vabsq_f32(vld1q_f32(p.add(4))));
            m2 = vmaxnmq_f32(m2, vabsq_f32(vld1q_f32(p.add(8))));
            m3 = vmaxnmq_f32(m3, vabsq_f32(vld1q_f32(p.add(12))));
        }
        let rem = it.remainder();
        if rem.len() >= 8 {
            let p = rem.as_ptr();
            m0 = vmaxnmq_f32(m0, vabsq_f32(vld1q_f32(p)));
            m1 = vmaxnmq_f32(m1, vabsq_f32(vld1q_f32(p.add(4))));
        }
        let m = vmaxnmq_f32(vmaxnmq_f32(m0, m1), vmaxnmq_f32(m2, m3));
        return vmaxnmvq_f32(m);
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    return wasm::absmax(x);
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    {
        // 16 independent lanes so the reduction vectorizes (max is exact in any order); `v > m` skips NaN as `max` does,
        // and is one instruction
        let mut m = [0f32; 16];
        let mut it = x.chunks_exact(16);
        for c in &mut it {
            for l in 0..16 {
                let v = c[l].abs();
                m[l] = if v > m[l] { v } else { m[l] };
            }
        }
        for c in it.remainder().chunks_exact(8) {
            for l in 0..8 {
                let v = c[l].abs();
                m[l] = if v > m[l] { v } else { m[l] };
            }
        }
        m.iter().fold(0f32, |a, &b| a.max(b))
    }
}

/// 8 values times `inv`, rounded half away from zero, to int8.
#[inline(always)]
fn quant8(x: &[f32], inv: f32, out: &mut [i8]) {
    #[cfg(target_arch = "aarch64")]
    #[allow(unsafe_code)]
    // SAFETY: NEON is mandatory on aarch64; x and out hold 8 values (asserted).
    unsafe {
        use core::arch::aarch64::*;
        assert!(x.len() >= 8 && out.len() >= 8);
        let v = vdupq_n_f32(inv);
        let a = vcvtaq_s32_f32(vmulq_f32(vld1q_f32(x.as_ptr()), v));
        let b = vcvtaq_s32_f32(vmulq_f32(vld1q_f32(x.as_ptr().add(4)), v));
        vst1_s8(out.as_mut_ptr(), vqmovn_s16(vcombine_s16(vqmovn_s32(a), vqmovn_s32(b))));
    }
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
    {
        wasm::quant8(x, inv, out);
        return;
    }
    #[cfg(not(any(target_arch = "aarch64", all(target_arch = "wasm32", target_feature = "simd128"))))]
    for (v, o) in x[..8].iter().zip(out[..8].iter_mut()) {
        let r = v * inv;
        *o = (r + if r >= 0.0 { 0.5 } else { -0.5 }) as i8; // round half away from zero
    }
}

/// One kernel call: rp (1, 2) row pairs x the 4 output pairs of one panel, 2 x 2 blocks of f32 into t[row pair][pair].
#[allow(clippy::too_many_arguments)]
#[inline(always)]
fn tile(path: Path, rp: usize, int4: bool, a: &[i8], sa: &[f32], w: &[u8], sw: &[f32], k: usize, g: usize, t: &mut [[[f32; 4]; 4]; RPMAX]) {
    let ng = k / g;
    assert!((1..=RPMAX).contains(&rp) && a.len() >= rp * 2 * k && sa.len() >= rp * ng * 4);
    assert!(w.len() >= k * if int4 { 4 } else { 8 } && sw.len() >= ng * 8 && g % 16 == 0 && k % g == 0);
    match path {
        #[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux")))]
        Path::Neon => {
            #[allow(unsafe_code)]
            // SAFETY: as above; ARMv7 NEON is enabled.
            unsafe {
                match (rp, int4) {
                    (2, true) => neon_arm::plain::<2, true>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (2, false) => neon_arm::plain::<2, false>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (_, true) => neon_arm::plain::<1, true>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (_, false) => neon_arm::plain::<1, false>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                }
            }
        }
        #[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
        Path::Wasm => {
            #[allow(unsafe_code)]
            // SAFETY: as above.
            unsafe {
                match (rp, int4) {
                    (2, true) => wasm::tile::<2, true>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (2, false) => wasm::tile::<2, false>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (_, true) => wasm::tile::<1, true>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                    (_, false) => wasm::tile::<1, false>(a.as_ptr(), sa.as_ptr(), w.as_ptr(), sw.as_ptr(), k, g, t),
                }
            }
        }
        _ => tile_scalar(rp, int4, a, sa, w, sw, k, g, t),
    }
}

/// The integer product in plain Rust, same layout and lane order (MMLA_LANES).
#[allow(clippy::too_many_arguments)]
fn tile_scalar(rp: usize, int4: bool, a: &[i8], sa: &[f32], w: &[u8], sw: &[f32], k: usize, g: usize, t: &mut [[[f32; 4]; 4]; RPMAX]) {
    let ng = k / g;
    let wv = |o: usize, kk: usize| -> i32 {
        let base = (o / 2) * 16 + (o % 2) * 8 + kk % 8;
        if int4 {
            let b = w[base + (kk / 16) * 64];
            (if (kk / 8) % 2 == 0 { b << 4 } else { b & 0xf0 }) as i8 as i32
        } else {
            w[base + (kk / 8) * 64] as i8 as i32
        }
    };
    for r in 0..rp {
        for pp in 0..4 {
            for (lane, &(ri, oi)) in MMLA_LANES.iter().enumerate() {
                let o = 2 * pp + oi;
                let mut f = 0f32;
                for c in 0..ng {
                    let mut d = 0i32;
                    for kk in c * g..(c + 1) * g {
                        d += a[r * 2 * k + (kk / 8) * 16 + ri * 8 + kk % 8] as i32 * wv(o, kk);
                    }
                    f += d as f32 * (sa[(r * ng + c) * 4 + lane] * sw[c * 8 + o]);
                }
                t[r][pp][lane] = f;
            }
        }
    }
}

#[cfg(target_arch = "aarch64")]
#[allow(unsafe_code, clippy::needless_range_loop)]
mod neon {
    //! The integer kernels of aarch64. Each multiplies a tile of rows x one panel of 8 outputs (or two, for a few rows) with
    //! exact integer sums per group, then fuses sum * (weight scale * row scale) onto the float sums, then adds the bias:
    //! the same bits whatever the tile. The tiles that do most of the work (`smmla_tile`, `sdot_tile`) are in assembly: they
    //! fill the register file, and a compiler spills.
    use core::arch::aarch64::*;
    use core::array::from_fn;

    /// The most rows of an `sdot` tile, and row pairs of an `smmla` tile.
    pub const ROWS4: usize = 8;
    pub const PAIRS: usize = 4;

    /// The most rows to take two panels at a time for with `sdot`: Apple's four multiplies a cycle want 12 sums or more.
    pub const TWO: usize = if cfg!(target_vendor = "apple") { 4 } else { 2 };

    /// The sums of a group of at most SMALL start at the bits of 1.5 * 2^23. They stay under 2^22 (127 * 128 * 256), so the
    /// bits are those of the float 1.5 * 2^23 + sum and a subtraction makes that the sum; scvtf takes a Cortex or Neoverse
    /// core four times as long.
    const SMALL: usize = 256;
    const START: f32 = 12_582_912.0;

    /// From the start of a cache line on: the tiles load two vectors at a time, which costs more across two lines.
    #[repr(align(64))]
    struct Line<T>(T);

    /// Where the sums of a group of g start.
    fn starts(g: usize) -> &'static [f32; 8] {
        static SMALLS: [Line<[f32; 8]>; 2] = [Line([START; 8]), Line([0.0; 8])];
        &SMALLS[(g > SMALL) as usize].0
    }

    /// The sum of a group as a float; it started at the bits of `start`, for a group over SMALL 0.
    #[inline(always)]
    fn float(sum: int32x4_t, start: float32x4_t, small: bool) -> float32x4_t {
        // SAFETY: NEON is mandatory on aarch64.
        unsafe { if small { vsubq_f32(vreinterpretq_f32_s32(sum), start) } else { vcvtq_f32_s32(sum) } }
    }

    /// Whether the groups are for the tiles in assembly (int4 ones over SMALL there are none).
    fn whole(int4: bool, g: usize) -> bool {
        g % 32 == 0 && (!int4 || g <= SMALL)
    }

    /// The tile for int4 weights, for int8 ones, or for groups over SMALL.
    macro_rules! tile_for {
        ($int4:expr, $g:expr, $a:ident $b:ident $c:ident) => {
            if $int4 {
                $a
            } else if $g <= SMALL {
                $b
            } else {
                $c
            }
        };
    }

    /// Splits `n` rows (or pairs) into tiles of `max`, the last two evened out: no tail of one row, which would wait for its
    /// own sums. `f`: the first row, the rows.
    #[inline(always)]
    fn tiles(n: usize, max: usize, mut f: impl FnMut(usize, usize)) {
        let mut at = 0;
        while at < n {
            let left = n - at;
            let t = if left > max && left < 2 * max { left.div_ceil(2) } else { left.min(max) };
            f(at, t);
            at += t;
        }
    }

    /// Asks for weights of the next panel while this one is multiplied: they come from memory (a model is larger than the
    /// caches), and a panel is so short that the CPU has just begun to foresee it. It does so for the rest of a long one.
    pub fn fetch(w: &[u8]) {
        for w in w.chunks(64) {
            // SAFETY: a hint, no access.
            unsafe { core::arch::asm!("prfm pldl1keep, [{w}]", w = in(reg) w.as_ptr(), options(nostack, preserves_flags, readonly)) };
        }
    }

    /// Adds the bias to 8 results and writes them.
    #[inline(always)]
    unsafe fn put(f: [float32x4_t; 2], bias: *const f32, to: *mut f32) {
        // SAFETY: the caller's 8 bias values and 8 places.
        unsafe {
            vst1q_f32(to, vaddq_f32(f[0], vld1q_f32(bias)));
            vst1q_f32(to.add(4), vaddq_f32(f[1], vld1q_f32(bias.add(4))));
        }
    }

    /// An int4 panel of k * 8 weights as int8 (times 16) in the same order: `V` vectors of low nibbles, then of high ones.
    pub unsafe fn unpack<const V: usize>(w: *const u8, k: usize, out: &mut [i8]) {
        assert!(out.len() >= k * 8);
        // SAFETY: the caller's panel of k * 4 bytes, k a multiple of 16: whole blocks of V (2, 4) vectors.
        unsafe {
            let mask = vdupq_n_s8(0xf0u8 as i8);
            for b in 0..k / (4 * V) {
                let (from, to) = (w.add(b * 16 * V) as *const i8, out.as_mut_ptr().add(b * 32 * V));
                for v in 0..V {
                    let x = vld1q_s8(from.add(16 * v));
                    vst1q_s8(to.add(16 * v), vshlq_n_s8::<4>(x));
                    vst1q_s8(to.add(16 * (V + v)), vandq_s8(x, mask));
                }
            }
        }
    }

    macro_rules! smmla {
        ($acc:expr, $a:expr, $w:expr) => {
            // smmla (the i8mm intrinsics are still unstable in core::arch)
            core::arch::asm!("smmla {acc:v}.4s, {a:v}.16b, {w:v}.16b", acc = inout(vreg) $acc, a = in(vreg) $a, w = in(vreg) $w, options(pure, nomem, nostack))
        };
    }

    macro_rules! sdot_lane {
        ($acc:expr, $w:expr, $a:expr, $l:literal) => {
            // sdot by element (vdotq_laneq_s32 is still unstable in core::arch)
            core::arch::asm!(concat!("sdot {acc:v}.4s, {w:v}.16b, {a:v}.4b[", $l, "]"), acc = inout(vreg) $acc, w = in(vreg) $w, a = in(vreg) $a, options(pure, nomem, nostack))
        };
    }

    /// i8mm: `rows` rows, packed in pairs, x one panel (`two`, for two rows: two); row r's sums +
    /// bias at out + r * stride.
    #[allow(clippy::too_many_arguments)]
    #[target_feature(enable = "i8mm")]
    pub unsafe fn panel_mm<const INT4: bool>(a: *const i8, sa: *const f32, rows: usize, w: *const u8, sw: *const f32, two: bool, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
        // SAFETY: the caller's: the row pairs of 2k codes in a and of ng x 4 scales in sa, one panel or two, 8 bias values
        // each, rows of as many outputs.
        unsafe {
            if two {
                return mmla::<1, 2, INT4>(a, sa, w, sw, k, ng, g, bias, out, stride, rows);
            }
            let whole = whole(INT4, g);
            let pairs = rows.div_ceil(2);
            let mut p = 0;
            while p < pairs {
                let left = pairs - p;
                // the last two tiles evened out, but 4 pairs in one
                let n = if !whole { left.min(2) } else if left == PAIRS { left } else if left == 5 { 3 } else { left.min(3) };
                let (a, sa, out, rows) = (a.add(p * 2 * k), sa.add(p * ng * 4), out.add(2 * p * stride), rows - 2 * p);
                let v = w as *const i8;
                match n {
                    4 => tile_for!(INT4, g, smmla4_int4 smmla4_int8 smmla4_big)(a, sa, v, sw, k, ng, g, bias, out, stride, rows),
                    3 => tile_for!(INT4, g, smmla3_int4 smmla3_int8 smmla3_big)(a, sa, v, sw, k, ng, g, bias, out, stride, rows),
                    2 if whole => tile_for!(INT4, g, smmla2_int4 smmla2_int8 smmla2_big)(a, sa, v, sw, k, ng, g, bias, out, stride, rows),
                    2 => mmla::<2, 1, INT4>(a, sa, w, sw, k, ng, g, bias, out, stride, rows),
                    _ => mmla::<1, 1, INT4>(a, sa, w, sw, k, ng, g, bias, out, stride, rows),
                }
                p += n;
            }
        }
    }

    /// The results of row pairs x 4 output pairs (MMLA_LANES) + bias: the first `rows` rows of them.
    #[inline(always)]
    unsafe fn put_pairs(f: &[[float32x4_t; 4]], bias: *const f32, out: *mut f32, stride: usize, rows: usize) {
        for (r, f) in f.iter().enumerate() {
            // SAFETY: the caller's 8 bias values and rows of 8 outputs; NEON is mandatory on aarch64.
            unsafe {
                let f = f.map(|f| vreinterpretq_f64_f32(f));
                put([vreinterpretq_f32_f64(vzip1q_f64(f[0], f[1])), vreinterpretq_f32_f64(vzip1q_f64(f[2], f[3]))], bias, out.add(2 * r * stride));
                if 2 * r + 1 < rows {
                    put([vreinterpretq_f32_f64(vzip2q_f64(f[0], f[1])), vreinterpretq_f32_f64(vzip2q_f64(f[2], f[3]))], bias, out.add((2 * r + 1) * stride));
                }
            }
        }
    }

    /// i8mm: one smmla per (row pair, output pair) and 8 k gives the whole 2 x 2 block (MMLA_LANES): R row pairs x the 4
    /// output pairs of P panels. Only the first `rows` of the 2R rows are written.
    #[allow(clippy::too_many_arguments)]
    #[inline]
    #[target_feature(enable = "i8mm")]
    unsafe fn mmla<const R: usize, const P: usize, const INT4: bool>(a: *const i8, sa: *const f32, w: *const u8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize, rows: usize) {
        // SAFETY: the caller's (`panel_mm`).
        unsafe {
            let mask = vdupq_n_s8(0xf0u8 as i8);
            let mut accf = [[[vdupq_n_f32(0.0); 4]; R]; P];
            let w = w as *const i8;
            let small = g <= SMALL;
            let start = vdupq_n_f32(if small { START } else { 0.0 });
            for c in 0..ng {
                let mut acc = [[[vreinterpretq_s32_f32(start); 4]; R]; P];
                for kk in (c * g..(c + 1) * g).step_by(if INT4 { 16 } else { 8 }) {
                    for p in 0..P {
                        if INT4 {
                            let v: [int8x16_t; 4] = from_fn(|i| vld1q_s8(w.add((p * k + kk) * 4 + 16 * i)));
                            for r in 0..R {
                                let x = vld1q_s8(a.add((r * k + kk) * 2));
                                for i in 0..4 {
                                    smmla!(acc[p][r][i], x, vshlq_n_s8::<4>(v[i]));
                                }
                            }
                            for r in 0..R {
                                let x = vld1q_s8(a.add((r * k + kk) * 2 + 16));
                                for i in 0..4 {
                                    smmla!(acc[p][r][i], x, vandq_s8(v[i], mask));
                                }
                            }
                        } else {
                            let x: [int8x16_t; R] = from_fn(|r| vld1q_s8(a.add((r * k + kk) * 2)));
                            for i in 0..4 {
                                let v = vld1q_s8(w.add((p * k + kk) * 8 + 16 * i));
                                for r in 0..R {
                                    smmla!(acc[p][r][i], x[r], v);
                                }
                            }
                        }
                    }
                }
                for p in 0..P {
                    // the scales of outputs 2i, 2i + 1, twice
                    let s: [float32x4_t; 4] = from_fn(|i| {
                        let s = vld1_f32(sw.add((p * ng + c) * 8 + 2 * i));
                        vcombine_f32(s, s)
                    });
                    for r in 0..R {
                        let x = vld1q_f32(sa.add((r * ng + c) * 4));
                        for i in 0..4 {
                            accf[p][r][i] = vfmaq_f32(accf[p][r][i], float(acc[p][r][i], start, small), vmulq_f32(x, s[i]));
                        }
                    }
                }
            }
            for (p, f) in accf.iter().enumerate() {
                put_pairs(f, bias.add(8 * p), out.add(8 * p), stride, rows);
            }
        }
    }

    /// The sums of a group (of `small`: they started at the bits of START, in vector $s) as floats.
    macro_rules! float {
        (small, $v:literal, $s:literal) => {
            concat!("fsub v", $v, ".4s, v", $v, ".4s, v", $s, ".4s\n")
        };
        (big, $v:literal, $s:literal) => {
            concat!("scvtf v", $v, ".4s, v", $v, ".4s\n")
        };
    }

    /// Code for 32 k in `smmla_tile`: for every 8 k the row pairs, then each of the 4 vectors of weights times them all.
    macro_rules! smmla_step {
        (int8, $(($a:literal $x:literal $i0:literal $i1:literal $i2:literal $i3:literal))*) => {
            concat!(
                ".rept 4\n",
                $("ldr q", $x, ", [{", $a, "}], #16\n",)*
                "ldp q27, q28, [{w}], #32\nldp q29, q30, [{w}], #32\n",
                $("smmla v", $i0, ".4s, v", $x, ".16b, v27.16b\n",)*
                $("smmla v", $i1, ".4s, v", $x, ".16b, v28.16b\n",)*
                $("smmla v", $i2, ".4s, v", $x, ".16b, v29.16b\n",)*
                $("smmla v", $i3, ".4s, v", $x, ".16b, v30.16b\n",)*
                ".endr"
            )
        };
        // the low nibbles are the first 8 k, the high ones the next
        (int4, $(($a:literal $x:literal $i0:literal $i1:literal $i2:literal $i3:literal))*) => {
            concat!(
                "movi v28.16b, #0xf0\n",
                ".rept 2\n",
                $("ldr q", $x, ", [{", $a, "}], #16\n",)*
                "ldr q27, [{w}]\nshl v27.16b, v27.16b, #4\n", $("smmla v", $i0, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}, #16]\nshl v27.16b, v27.16b, #4\n", $("smmla v", $i1, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}, #32]\nshl v27.16b, v27.16b, #4\n", $("smmla v", $i2, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}, #48]\nshl v27.16b, v27.16b, #4\n", $("smmla v", $i3, ".4s, v", $x, ".16b, v27.16b\n",)*
                $("ldr q", $x, ", [{", $a, "}], #16\n",)*
                "ldr q27, [{w}], #16\nand v27.16b, v27.16b, v28.16b\n", $("smmla v", $i0, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}], #16\nand v27.16b, v27.16b, v28.16b\n", $("smmla v", $i1, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}], #16\nand v27.16b, v27.16b, v28.16b\n", $("smmla v", $i2, ".4s, v", $x, ".16b, v27.16b\n",)*
                "ldr q27, [{w}], #16\nand v27.16b, v27.16b, v28.16b\n", $("smmla v", $i3, ".4s, v", $x, ".16b, v27.16b\n",)*
                ".endr"
            )
        };
    }

    /// The end of a group in `smmla_tile` for two outputs: their scales, each row pair's int sums, float sums.
    macro_rules! smmla_end {
        ($size:ident, $(($x:literal $p:literal $i:literal $f:literal))*) => {
            concat!(
                "ld1r {{v27.2d}}, [{sw}], #8\n",
                $("fmul v", $p, ".4s, v", $x, ".4s, v27.4s\n",)*
                $(float!($size, $i, "31"),)*
                $("fmla v", $f, ".4s, v", $i, ".4s, v", $p, ".4s\n",)*
            )
        };
    }

    /// i8mm: a tile of row pairs x one panel, groups of `whole`. Registers: int sums 0..=11, float sums 12..=23, row pairs (at
    /// the end of a group their scales) 24..=26, 27..=30 what is at hand, START 31. Per pair: its number, its pointers to
    /// codes and scales, its registers, the pointers to its two rows of results.
    macro_rules! smmla_tile {
        ($name:ident $pairs:literal $weights:ident $size:ident $(($r:literal $a:ident $s:ident $an:literal $sn:literal $x:literal $p:literal $i0:literal $i1:literal $i2:literal $i3:literal $f0:literal $f1:literal $f2:literal $f3:literal $o:ident $u:ident $on:literal $un:literal))*) => {
            #[allow(clippy::too_many_arguments)]
            #[target_feature(enable = "i8mm")]
            unsafe fn $name(a: *const i8, sa: *const f32, w: *const i8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize, rows: usize) {
                let mut none = [0f32; 8]; // for the row missing in the last pair
                let mut row = |r: usize| if r < rows { out.wrapping_add(r * stride) } else { none.as_mut_ptr() };
                // SAFETY: reads the caller's (`panel_mm`) row pairs, their scales, a panel, its scales and bias, ng > 0
                // groups of g > 0; writes 8 values of each of its rows.
                unsafe {
                    core::arch::asm!(
                        $(concat!("movi v", $f0, ".2d, #0\nmovi v", $f1, ".2d, #0\nmovi v", $f2, ".2d, #0\nmovi v", $f3, ".2d, #0"),)*
                        "2:",
                        $(concat!("ldp q", $i0, ", q", $i1, ", [{start}]\nldp q", $i2, ", q", $i3, ", [{start}]"),)*
                        "mov {n}, {turns}",
                        "3:", // 32 k
                        smmla_step!($weights, $(($an $x $i0 $i1 $i2 $i3))*),
                        "subs {n}, {n}, #1",
                        "b.ne 3b",
                        $(concat!("ldr q", $x, ", [{", $sn, "}], #16"),)*
                        smmla_end!($size, $(($x $p $i0 $f0))*),
                        smmla_end!($size, $(($x $p $i1 $f1))*),
                        smmla_end!($size, $(($x $p $i2 $f2))*),
                        smmla_end!($size, $(($x $p $i3 $f3))*),
                        "subs {c}, {c}, #1",
                        "b.ne 2b",
                        "ldp q30, q31, [{bias}]",
                        $(
                            // the first row of a pair is in lanes 0 and 1 (MMLA_LANES), the second in 2 and 3
                            concat!("zip1 v24.2d, v", $f0, ".2d, v", $f1, ".2d\nzip1 v25.2d, v", $f2, ".2d, v", $f3, ".2d"),
                            concat!("zip2 v26.2d, v", $f0, ".2d, v", $f1, ".2d\nzip2 v27.2d, v", $f2, ".2d, v", $f3, ".2d"),
                            "fadd v24.4s, v24.4s, v30.4s\nfadd v25.4s, v25.4s, v31.4s\nfadd v26.4s, v26.4s, v30.4s\nfadd v27.4s, v27.4s, v31.4s",
                            concat!("stp q24, q25, [{", $on, "}]\nstp q26, q27, [{", $un, "}]"),
                        )*
                        $($a = inout(reg) a.add($r * 2 * k) => _, $s = inout(reg) sa.add($r * 4 * ng) => _, $o = in(reg) row(2 * $r), $u = in(reg) row(2 * $r + 1),)*
                        w = inout(reg) w => _, sw = inout(reg) sw => _, c = inout(reg) ng => _, n = out(reg) _,
                        turns = in(reg) g / 32, start = in(reg) starts(g).as_ptr(), bias = in(reg) bias,
                        inout("v31") vld1q_f32(starts(g).as_ptr()) => _,
                        out("v0") _, out("v1") _, out("v2") _, out("v3") _, out("v4") _, out("v5") _, out("v6") _, out("v7") _,
                        out("v8") _, out("v9") _, out("v10") _, out("v11") _, out("v12") _, out("v13") _, out("v14") _, out("v15") _,
                        out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _, out("v22") _, out("v23") _,
                        out("v24") _, out("v25") _, out("v26") _, out("v27") _, out("v28") _, out("v29") _, out("v30") _,
                        options(nostack)
                    );
                }
            }
        };
    }
    /// The same tile for int4 weights, for int8 ones, and for groups over SMALL.
    macro_rules! smmla_tiles {
        ($int4:ident $int8:ident $big:ident $pairs:literal $($row:tt)*) => {
            smmla_tile!($int4 $pairs int4 small $($row)*);
            smmla_tile!($int8 $pairs int8 small $($row)*);
            smmla_tile!($big $pairs int8 big $($row)*);
        };
    }
    smmla_tiles!(smmla2_int4 smmla2_int8 smmla2_big 2
        (0 a0 s0 "a0" "s0" "24" "28" "0" "1" "2" "3" "12" "13" "14" "15" o0 u0 "o0" "u0")
        (1 a1 s1 "a1" "s1" "25" "29" "4" "5" "6" "7" "16" "17" "18" "19" o1 u1 "o1" "u1"));
    smmla_tiles!(smmla3_int4 smmla3_int8 smmla3_big 3
        (0 a0 s0 "a0" "s0" "24" "28" "0" "1" "2" "3" "12" "13" "14" "15" o0 u0 "o0" "u0")
        (1 a1 s1 "a1" "s1" "25" "29" "4" "5" "6" "7" "16" "17" "18" "19" o1 u1 "o1" "u1")
        (2 a2 s2 "a2" "s2" "26" "30" "8" "9" "10" "11" "20" "21" "22" "23" o2 u2 "o2" "u2"));

    /// The end of a group in `smmla_tall` for two outputs, the float sums of which are at $j in each pair's.
    macro_rules! smmla_tall_end {
        ($size:ident $j:literal $(($x:literal $i:literal $at:literal))*) => {
            concat!(
                "ld1r {{v27.2d}}, [{sw}], #8\n",
                $(
                    "ldr q20, [{f}, #", $at, "+", $j, "]\nfmul v21.4s, v", $x, ".4s, v27.4s\n", float!($size, $i, "31"),
                    "fmla v20.4s, v", $i, ".4s, v21.4s\nstr q20, [{f}, #", $at, "+", $j, "]\n",
                )*
            )
        };
    }

    /// i8mm: 4 row pairs x one panel, groups of `whole`, in one pass over its weights, which two tiles of 2 pairs would read
    /// (and unpack) twice. Registers: int sums 0..=15, row pairs (at the end of a group their scales) 16..=19, the rest as in
    /// `smmla_tile`; the float sums are in memory, as in `sdot_tile`.
    macro_rules! smmla_tall {
        ($name:ident $weights:ident $size:ident $(($r:literal $a:ident $s:ident $an:literal $sn:literal $x:literal $i0:literal $i1:literal $i2:literal $i3:literal $at:literal $on:literal))*) => {
            #[allow(clippy::too_many_arguments)]
            #[target_feature(enable = "i8mm")]
            unsafe fn $name(a: *const i8, sa: *const f32, w: *const i8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize, rows: usize) {
                let mut f = core::mem::MaybeUninit::<Line<[[f32; 16]; 4]>>::uninit();
                let mut none = [0f32; 8]; // for the last row if it is missing
                let last = if rows < 8 { none.as_mut_ptr() } else { out.wrapping_add(7 * stride) };
                // SAFETY: reads the caller's (`panel_mm`) 4 row pairs, their scales, a panel, its scales and bias, ng > 0
                // groups of g > 0; writes f, then 8 values of each of its rows.
                unsafe {
                    core::arch::asm!(
                        "movi v28.2d, #0",
                        $(concat!("stp q28, q28, [{f}, #", $at, "]\nstp q28, q28, [{f}, #", $at, "+32]"),)*
                        "2:",
                        $(concat!("ldp q", $i0, ", q", $i1, ", [{start}]\nldp q", $i2, ", q", $i3, ", [{start}]"),)*
                        "mov {n}, {turns}",
                        "3:", // 32 k
                        smmla_step!($weights, $(($an $x $i0 $i1 $i2 $i3))*),
                        "subs {n}, {n}, #1",
                        "b.ne 3b",
                        $(concat!("ldr q", $x, ", [{", $sn, "}], #16"),)*
                        smmla_tall_end!($size "0" $(($x $i0 $at))*),
                        smmla_tall_end!($size "16" $(($x $i1 $at))*),
                        smmla_tall_end!($size "32" $(($x $i2 $at))*),
                        smmla_tall_end!($size "48" $(($x $i3 $at))*),
                        "subs {c}, {c}, #1",
                        "b.ne 2b",
                        "ldp q30, q31, [{bias}]",
                        $(
                            // the first row of a pair is in lanes 0 and 1 (MMLA_LANES), the second in 2 and 3
                            concat!("ldp q20, q21, [{f}, #", $at, "]\nldp q27, q28, [{f}, #", $at, "+32]"),
                            "zip1 v16.2d, v20.2d, v21.2d\nzip1 v17.2d, v27.2d, v28.2d\nzip2 v18.2d, v20.2d, v21.2d\nzip2 v19.2d, v27.2d, v28.2d",
                            "fadd v16.4s, v16.4s, v30.4s\nfadd v17.4s, v17.4s, v31.4s\nfadd v18.4s, v18.4s, v30.4s\nfadd v19.4s, v19.4s, v31.4s",
                            concat!("stp q16, q17, [{out}]\nadd {out}, {out}, {stride}\nstp q18, q19, [{", $on, "}]\nadd {out}, {out}, {stride}"),
                        )*
                        $($a = inout(reg) a.add($r * 2 * k) => _, $s = inout(reg) sa.add($r * 4 * ng) => _,)*
                        w = inout(reg) w => _, sw = inout(reg) sw => _, c = inout(reg) ng => _, n = out(reg) _,
                        turns = in(reg) g / 32, start = in(reg) starts(g).as_ptr(), f = in(reg) f.as_mut_ptr(),
                        bias = in(reg) bias, out = inout(reg) out => _, stride = in(reg) stride * 4, last = in(reg) last,
                        inout("v31") vld1q_f32(starts(g).as_ptr()) => _,
                        out("v0") _, out("v1") _, out("v2") _, out("v3") _, out("v4") _, out("v5") _, out("v6") _, out("v7") _,
                        out("v8") _, out("v9") _, out("v10") _, out("v11") _, out("v12") _, out("v13") _, out("v14") _, out("v15") _,
                        out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _,
                        out("v27") _, out("v28") _, out("v29") _, out("v30") _,
                        options(nostack)
                    );
                }
            }
        };
        ($($name:ident $weights:ident $size:ident),*) => {
            $(smmla_tall!($name $weights $size
                (0 a0 s0 "a0" "s0" "16" "0" "1" "2" "3" "0" "out")
                (1 a1 s1 "a1" "s1" "17" "4" "5" "6" "7" "64" "out")
                (2 a2 s2 "a2" "s2" "18" "8" "9" "10" "11" "128" "out")
                (3 a3 s3 "a3" "s3" "19" "12" "13" "14" "15" "192" "last"));)*
        };
    }
    smmla_tall!(smmla4_int4 int4 small, smmla4_int8 int8 small, smmla4_big int8 big);

    /// dotprod, `sdot` layout: `rows` rows x one panel (`two`, for at most 4 rows: two); row r's sums + bias at
    /// out + r * stride.
    #[allow(clippy::too_many_arguments)]
    #[target_feature(enable = "dotprod")]
    pub unsafe fn panel4<const INT4: bool>(q: *const i8, sa: *const f32, rows: usize, w: *const u8, sw: *const f32, two: bool, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
        // SAFETY: the caller's: rows of k codes in q and of ng scales in sa, one panel or two, 8 bias values each, rows of as
        // many outputs.
        unsafe {
            if two {
                return match rows {
                    1 => dot4::<1, 2, 4, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    2 => dot4::<2, 2, 2, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    3 => dot4::<3, 2, 1, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    _ => dot4::<4, 2, 1, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                };
            }
            tiles(rows, if whole(INT4, g) { ROWS4 } else { 4 }, |r, n| {
                let (q, sa, out) = (q.add(r * k), sa.add(r * ng), out.add(r * stride));
                let v = w as *const i8;
                match n {
                    8 => tile_for!(INT4, g, sdot8_int4 sdot8_int8 sdot8_big)(q, sa, v, sw, k, ng, g, bias, out, stride),
                    7 => tile_for!(INT4, g, sdot7_int4 sdot7_int8 sdot7_big)(q, sa, v, sw, k, ng, g, bias, out, stride),
                    6 => tile_for!(INT4, g, sdot6_int4 sdot6_int8 sdot6_big)(q, sa, v, sw, k, ng, g, bias, out, stride),
                    5 => tile_for!(INT4, g, sdot5_int4 sdot5_int8 sdot5_big)(q, sa, v, sw, k, ng, g, bias, out, stride),
                    4 => dot4::<4, 1, 1, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    3 => dot4::<3, 1, 2, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    2 => dot4::<2, 1, 4, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    _ => dot4::<1, 1, 4, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                }
            });
        }
    }

    /// The results of rows x 8 outputs + bias.
    #[inline(always)]
    unsafe fn put_rows(f: &[[float32x4_t; 2]], bias: *const f32, out: *mut f32, stride: usize) {
        for (r, f) in f.iter().enumerate() {
            // SAFETY: the caller's 8 bias values and rows of 8 outputs.
            unsafe { put(*f, bias, out.add(r * stride)) };
        }
    }

    /// dotprod: R rows x P panels of 8 outputs. Per 16 k each row's 16 activations are in one register, used by lane (4 k
    /// each) against 2 vectors of 4 outputs x 4 k. S sums per (row, 4 outputs), taken in turn: for a few rows one would wait
    /// for itself.
    #[allow(clippy::too_many_arguments)]
    #[inline]
    #[target_feature(enable = "dotprod")]
    unsafe fn dot4<const R: usize, const P: usize, const S: usize, const INT4: bool>(a: *const i8, sa: *const f32, w: *const u8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
        // SAFETY: the caller's (`panel4`).
        unsafe {
            let mask = vdupq_n_s8(0xf0u8 as i8);
            let mut accf = [[[vdupq_n_f32(0.0); 2]; R]; P];
            let w = w as *const i8;
            let small = g <= SMALL;
            let start = vdupq_n_f32(if small { START } else { 0.0 });
            for c in 0..ng {
                let mut acc: [[[[int32x4_t; 2]; R]; S]; P] = from_fn(|_| from_fn(|s| [[if s == 0 { vreinterpretq_s32_f32(start) } else { vdupq_n_s32(0) }; 2]; R]));
                for kk in (c * g..(c + 1) * g).step_by(16) {
                    let x: [int8x16_t; R] = from_fn(|r| vld1q_s8(a.add(r * k + kk)));
                    macro_rules! lane {
                        ($p:expr, $l:literal, $s:literal, $v:expr) => {
                            let v: [int8x16_t; 2] = $v;
                            for r in 0..R {
                                sdot_lane!(acc[$p][$s % S][r][0], v[0], x[r], $l);
                                sdot_lane!(acc[$p][$s % S][r][1], v[1], x[r], $l);
                            }
                        };
                    }
                    for p in 0..P {
                        if INT4 {
                            // per 8 k: low nibbles the 4 k at k, high nibbles those at k + 4
                            let w = w.add((p * k + kk) * 4);
                            let (v0, v1) = (vld1q_s8(w), vld1q_s8(w.add(16)));
                            lane!(p, "0", 0, [vshlq_n_s8::<4>(v0), vshlq_n_s8::<4>(v1)]);
                            lane!(p, "1", 1, [vandq_s8(v0, mask), vandq_s8(v1, mask)]);
                            let (v2, v3) = (vld1q_s8(w.add(32)), vld1q_s8(w.add(48)));
                            lane!(p, "2", 2, [vshlq_n_s8::<4>(v2), vshlq_n_s8::<4>(v3)]);
                            lane!(p, "3", 3, [vandq_s8(v2, mask), vandq_s8(v3, mask)]);
                        } else {
                            let w = w.add((p * k + kk) * 8);
                            lane!(p, "0", 0, [vld1q_s8(w), vld1q_s8(w.add(16))]);
                            lane!(p, "1", 1, [vld1q_s8(w.add(32)), vld1q_s8(w.add(48))]);
                            lane!(p, "2", 2, [vld1q_s8(w.add(64)), vld1q_s8(w.add(80))]);
                            lane!(p, "3", 3, [vld1q_s8(w.add(96)), vld1q_s8(w.add(112))]);
                        }
                    }
                }
                for p in 0..P {
                    let sw = sw.add((p * ng + c) * 8);
                    let s = [vld1q_f32(sw), vld1q_f32(sw.add(4))];
                    for r in 0..R {
                        let x = *sa.add(r * ng + c);
                        for h in 0..2 {
                            let d = (1..S).fold(acc[p][0][r][h], |d, s| vaddq_s32(d, acc[p][s][r][h]));
                            accf[p][r][h] = vfmaq_f32(accf[p][r][h], float(d, start, small), vmulq_n_f32(s[h], x));
                        }
                    }
                }
            }
            for (p, f) in accf.iter().enumerate() {
                put_rows(f, bias.add(8 * p), out.add(8 * p), stride);
            }
        }
    }

    /// Code for 32 k in `sdot_tile`: for every 16 k the rows, then for each 4 k (a lane of them) the 2 vectors of weights times
    /// them all.
    macro_rules! sdot_step {
        (@ $load:literal $l:literal $(($a:literal $x:literal $i0:literal $i1:literal))*) => {
            concat!($load, $("sdot v", $i0, ".4s, v24.16b, v", $x, ".4b[", $l, "]\nsdot v", $i1, ".4s, v25.16b, v", $x, ".4b[", $l, "]\n",)*)
        };
        (@rows $(($a:literal $x:literal $i0:literal $i1:literal))*) => {
            concat!(".rept 2\n", $("ldr q", $x, ", [{", $a, "}], #16\n",)*)
        };
        (int8, $($row:tt)*) => {
            concat!(
                sdot_step!(@rows $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\n" "0" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\n" "1" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\n" "2" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\n" "3" $($row)*),
                ".endr"
            )
        };
        // the low nibbles are the first 4 k, the high ones the next
        (int4, $($row:tt)*) => {
            concat!(
                sdot_step!(@rows $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}]\nshl v24.16b, v24.16b, #4\nshl v25.16b, v25.16b, #4\n" "0" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\nand v24.16b, v24.16b, v27.16b\nand v25.16b, v25.16b, v27.16b\n" "1" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}]\nshl v24.16b, v24.16b, #4\nshl v25.16b, v25.16b, #4\n" "2" $($row)*),
                sdot_step!(@ "ldp q24, q25, [{w}], #32\nand v24.16b, v24.16b, v27.16b\nand v25.16b, v25.16b, v27.16b\n" "3" $($row)*),
                ".endr"
            )
        };
    }

    /// dotprod: a tile of rows x one panel, groups of `whole`. Registers: int sums 0..=15, the rows' activations 16..=23,
    /// weights (at the end of a group their scales) 24 and 25, START 26, the mask of the high nibbles 27, and 28..=31 to take
    /// the sums to those in memory (`f`), which are needed once a group. Per row: its number, its pointers to codes and
    /// scales, its registers, where its sums are in `f`.
    macro_rules! sdot_tile {
        ($name:ident $rows:literal $weights:ident $size:ident $(($r:literal $a:ident $an:literal $s:ident $x:literal $i0:literal $i1:literal $at:literal))*) => {
            #[allow(clippy::too_many_arguments)]
            #[target_feature(enable = "dotprod")]
            unsafe fn $name(a: *const i8, sa: *const f32, w: *const i8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
                let mut f = core::mem::MaybeUninit::<Line<[[f32; 8]; $rows]>>::uninit();
                // SAFETY: reads the caller's (`panel4`) rows, their scales, a panel, its scales and bias, ng > 0 groups of
                // g > 0; writes f, then 8 values of each of its rows.
                unsafe {
                    core::arch::asm!(
                        "movi v28.2d, #0",
                        $(concat!("stp q28, q28, [{f}, #", $at, "]"),)*
                        "2:",
                        $(concat!("ldp q", $i0, ", q", $i1, ", [{start}]"),)*
                        "mov {n}, {turns}",
                        "3:", // 32 k
                        sdot_step!($weights, $(($an $x $i0 $i1))*),
                        "subs {n}, {n}, #1",
                        "b.ne 3b",
                        "ldp q24, q25, [{sw}], #32",
                        $(
                            concat!("ldr s16, [{", stringify!($s), "}], #4\nldp q28, q29, [{f}, #", $at, "]"),
                            "fmul v30.4s, v24.4s, v16.s[0]\nfmul v31.4s, v25.4s, v16.s[0]",
                            concat!(float!($size, $i0, "26"), float!($size, $i1, "26")),
                            concat!("fmla v28.4s, v", $i0, ".4s, v30.4s\nfmla v29.4s, v", $i1, ".4s, v31.4s"),
                            concat!("stp q28, q29, [{f}, #", $at, "]"),
                        )*
                        "subs {c}, {c}, #1",
                        "b.ne 2b",
                        "ldp q24, q25, [{bias}]",
                        $(concat!("ldp q28, q29, [{f}, #", $at, "]\nfadd v28.4s, v28.4s, v24.4s\nfadd v29.4s, v29.4s, v25.4s\nstp q28, q29, [{out}]\nadd {out}, {out}, {stride}"),)*
                        $($a = inout(reg) a.add($r * k) => _, $s = inout(reg) sa.add($r * ng) => _,)*
                        w = inout(reg) w => _, sw = inout(reg) sw => _, c = inout(reg) ng => _, n = out(reg) _,
                        turns = in(reg) g / 32, start = in(reg) starts(g).as_ptr(), f = in(reg) f.as_mut_ptr(),
                        bias = in(reg) bias, out = inout(reg) out => _, stride = in(reg) stride * 4,
                        in("v26") vld1q_f32(starts(g).as_ptr()), in("v27") vdupq_n_u8(0xf0),
                        out("v0") _, out("v1") _, out("v2") _, out("v3") _, out("v4") _, out("v5") _, out("v6") _, out("v7") _,
                        out("v8") _, out("v9") _, out("v10") _, out("v11") _, out("v12") _, out("v13") _, out("v14") _, out("v15") _,
                        out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _, out("v22") _, out("v23") _,
                        out("v24") _, out("v25") _, out("v28") _, out("v29") _, out("v30") _, out("v31") _,
                        options(nostack)
                    );
                }
            }
        };
    }
    /// The same tile for int4 weights, for int8 ones, and for groups over SMALL.
    macro_rules! sdot_tiles {
        ($int4:ident $int8:ident $big:ident $rows:literal $($row:tt)*) => {
            sdot_tile!($int4 $rows int4 small $($row)*);
            sdot_tile!($int8 $rows int8 small $($row)*);
            sdot_tile!($big $rows int8 big $($row)*);
        };
    }
    sdot_tiles!(sdot5_int4 sdot5_int8 sdot5_big 5 (0 a0 "a0" s0 "16" "0" "1" "0") (1 a1 "a1" s1 "17" "2" "3" "32") (2 a2 "a2" s2 "18" "4" "5" "64") (3 a3 "a3" s3 "19" "6" "7" "96") (4 a4 "a4" s4 "20" "8" "9" "128"));
    sdot_tiles!(sdot6_int4 sdot6_int8 sdot6_big 6 (0 a0 "a0" s0 "16" "0" "1" "0") (1 a1 "a1" s1 "17" "2" "3" "32") (2 a2 "a2" s2 "18" "4" "5" "64") (3 a3 "a3" s3 "19" "6" "7" "96") (4 a4 "a4" s4 "20" "8" "9" "128") (5 a5 "a5" s5 "21" "10" "11" "160"));
    sdot_tiles!(sdot7_int4 sdot7_int8 sdot7_big 7 (0 a0 "a0" s0 "16" "0" "1" "0") (1 a1 "a1" s1 "17" "2" "3" "32") (2 a2 "a2" s2 "18" "4" "5" "64") (3 a3 "a3" s3 "19" "6" "7" "96") (4 a4 "a4" s4 "20" "8" "9" "128") (5 a5 "a5" s5 "21" "10" "11" "160") (6 a6 "a6" s6 "22" "12" "13" "192"));
    sdot_tiles!(sdot8_int4 sdot8_int8 sdot8_big 8 (0 a0 "a0" s0 "16" "0" "1" "0") (1 a1 "a1" s1 "17" "2" "3" "32") (2 a2 "a2" s2 "18" "4" "5" "64") (3 a3 "a3" s3 "19" "6" "7" "96") (4 a4 "a4" s4 "20" "8" "9" "128") (5 a5 "a5" s5 "21" "10" "11" "160") (6 a6 "a6" s6 "22" "12" "13" "192") (7 a7 "a7" s7 "23" "14" "15" "224"));

    /// Plain ARMv8.0 NEON, pair layout: `rows` rows x one panel, 4 rows x 4 outputs at a time; row r's sums + bias at
    /// out + r * stride.
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn panel<const INT4: bool>(q: *const i8, sa: *const f32, rows: usize, w: *const u8, sw: *const f32, u: &mut [i8], k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
        // SAFETY: the caller's: rows of k codes in q and of ng scales in sa, a panel, 8 bias values, rows of 8 outputs.
        unsafe {
            by_output::<INT4>(w, k, u);
            for h in 0..2 {
                let (w, sw, bias) = (u.as_ptr().add(h * 4 * k), sw.add(4 * h), bias.add(4 * h));
                tiles(rows, 4, |r, n| {
                    let (q, sa, out) = (q.add(r * k), sa.add(r * ng), out.add(r * stride + 4 * h));
                    match n {
                        4 => long::<4, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                        3 => long::<3, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                        2 => long::<2, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                        _ => long::<1, INT4>(q, sa, w, sw, k, ng, g, bias, out, stride),
                    }
                });
            }
        }
    }

    /// A panel of the pair layout as int8 codes (int4: -8..=7, not times 16) by output: 4 outputs, then the other 4; of
    /// each 16 k one output's 16 codes, then the next one's.
    unsafe fn by_output<const INT4: bool>(w: *const u8, k: usize, out: &mut [i8]) {
        assert!(out.len() >= k * 8);
        // SAFETY: the caller's panel of k * 4 (int4) or k * 8 bytes, k a multiple of 16.
        unsafe {
            let w = w as *const i8;
            for s in 0..k / 16 {
                for pair in 0..4 {
                    let (x, y) = if INT4 {
                        let v = vld1q_s8(w.add(s * 64 + 16 * pair));
                        (vshrq_n_s8::<4>(vshlq_n_s8::<4>(v)), vshrq_n_s8::<4>(v))
                    } else {
                        (vld1q_s8(w.add(s * 128 + 16 * pair)), vld1q_s8(w.add(s * 128 + 64 + 16 * pair)))
                    };
                    let (x, y) = (vreinterpretq_s64_s8(x), vreinterpretq_s64_s8(y));
                    let to = out.as_mut_ptr().add(pair / 2 * 4 * k + s * 64 + pair % 2 * 32);
                    vst1q_s8(to, vreinterpretq_s8_s64(vzip1q_s64(x, y)));
                    vst1q_s8(to.add(16), vreinterpretq_s8_s64(vzip2q_s64(x, y)));
                }
            }
        }
    }

    /// R rows x 4 outputs, one vector of sums each: smlal, smlal2 per 16 k. int8: a 16-bit lane holds two products
    /// (127 * 128 * 2), then sadalp. int4: it holds 32 (127 * 8 * 32), so there is nothing but the multiplies for 256 k.
    #[allow(clippy::too_many_arguments)]
    #[inline(always)]
    unsafe fn long<const R: usize, const INT4: bool>(a: *const i8, sa: *const f32, w: *const i8, sw: *const f32, k: usize, ng: usize, g: usize, bias: *const f32, out: *mut f32, stride: usize) {
        // SAFETY: the caller's (`panel`).
        unsafe {
            let across = |v: [int32x4_t; 4]| vpaddq_s32(vpaddq_s32(v[0], v[1]), vpaddq_s32(v[2], v[3]));
            let start = vdupq_n_f32(START);
            let mut accf = [vdupq_n_f32(0.0); R];
            for c in 0..ng {
                let (mut kk, end) = (c * g, (c + 1) * g);
                let mut sum = [vdupq_n_s32(0); R];
                while kk < end {
                    let stop = if INT4 { end.min(kk + 256) } else { end };
                    let mut short = [[vdupq_n_s16(0); 4]; R];
                    let mut acc = [[vdupq_n_s32(0); 4]; R];
                    while kk < stop {
                        let x: [int8x16_t; R] = from_fn(|r| vld1q_s8(a.add(r * k + kk)));
                        for o in 0..4 {
                            let v = vld1q_s8(w.add(kk * 4 + 16 * o));
                            for r in 0..R {
                                if INT4 {
                                    short[r][o] = vmlal_high_s8(vmlal_s8(short[r][o], vget_low_s8(x[r]), vget_low_s8(v)), x[r], v);
                                } else {
                                    acc[r][o] = vpadalq_s16(acc[r][o], vmlal_high_s8(vmull_s8(vget_low_s8(x[r]), vget_low_s8(v)), x[r], v));
                                }
                            }
                        }
                        kk += 16;
                    }
                    for r in 0..R {
                        sum[r] = vaddq_s32(sum[r], across(if INT4 { short[r].map(|v| vpaddlq_s16(v)) } else { acc[r] }));
                    }
                }
                let s = vld1q_f32(sw.add(c * 8));
                for r in 0..R {
                    let sum = if INT4 { vshlq_n_s32::<4>(sum[r]) } else { sum[r] };
                    let sum = if g <= SMALL { vaddq_s32(sum, vreinterpretq_s32_f32(start)) } else { sum };
                    accf[r] = vfmaq_f32(accf[r], float(sum, start, g <= SMALL), vmulq_n_f32(s, *sa.add(r * ng + c)));
                }
            }
            let b = vld1q_f32(bias);
            for r in 0..R {
                vst1q_f32(out.add(r * stride), vaddq_f32(accf[r], b));
            }
        }
    }
}

#[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux")))]
#[allow(unsafe_code, clippy::needless_range_loop)]
mod neon_arm {
    /// ARMv7 NEON: same widening multiply-accumulate as aarch64 `neon::plain` (vmull.s8 + vmlal.s8 + vpadal.s16),
    /// one output pair at a time so RP <= 2 row pairs hold at most 8 int32x4 accumulators in the 16 q registers.
    #[inline(never)]
    pub unsafe fn plain<const RP: usize, const INT4: bool>(a: *const i8, sa: *const f32, w: *const u8, sw: *const f32, k: usize, g: usize, t: &mut [[[f32; 4]; 4]; super::RPMAX]) {
        const { assert!(RP == 1 || RP == 2) };
        let ng = k / g;
        let steps = g / 16;
        // SAFETY: as `neon::plain`; ARMv7 NEON is enabled.
        unsafe {
            let mut accf = [[[0f32; 4]; 4]; RP];
            for pp in 0..4 {
                for c in 0..ng {
                    let mut sums = [[0i32; 4]; RP];
                    let wp0 = w.add(c * g * if INT4 { 4 } else { 8 } + 16 * pp);
                    let ap0_init = a.add(c * g * 2);
                    let stride_w: usize = 64;
                    if RP == 2 {
                        let s0 = sums[0].as_mut_ptr();
                        let s1 = sums[1].as_mut_ptr();
                        if INT4 {
                            core::arch::asm!(
                                "vmov.i32 q0, #0",
                                "vmov.i32 q1, #0",
                                "vmov.i32 q2, #0",
                                "vmov.i32 q3, #0",
                                "vmov.i32 q4, #0",
                                "vmov.i32 q5, #0",
                                "vmov.i32 q6, #0",
                                "vmov.i32 q7, #0",
                                "vmov.i8 q12, #0xf0",
                                "2:",
                                "pld [{wp}, #128]",
                                "vld1.8 {{d18, d19}}, [{wp}], {sw}",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap0}]!",
                                "vshl.i8 q8, q9, #4",
                                "vand q9, q9, q12",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q0, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q1, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q2, q15",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap1}]!",
                                "vpadal.s16 q3, q13",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q4, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q5, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q6, q15",
                                "subs {rem}, {rem}, #1",
                                "vpadal.s16 q7, q13",
                                "bne 2b",
                                "vpadd.i32 d0, d0, d1",
                                "vpadd.i32 d2, d2, d3",
                                "vpadd.i32 d0, d0, d2",
                                "vpadd.i32 d4, d4, d5",
                                "vpadd.i32 d6, d6, d7",
                                "vpadd.i32 d1, d4, d6",
                                "vst1.32 {{d0, d1}}, [{s0}]",
                                "vpadd.i32 d8, d8, d9",
                                "vpadd.i32 d10, d10, d11",
                                "vpadd.i32 d8, d8, d10",
                                "vpadd.i32 d12, d12, d13",
                                "vpadd.i32 d14, d14, d15",
                                "vpadd.i32 d9, d12, d14",
                                "vst1.32 {{d8, d9}}, [{s1}]",
                                wp = inout(reg) wp0 => _,
                                sw = in(reg) stride_w,
                                ap0 = inout(reg) ap0_init => _,
                                ap1 = inout(reg) ap0_init.add(2 * k) => _,
                                rem = inout(reg) steps => _,
                                s0 = in(reg) s0,
                                s1 = in(reg) s1,
                                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                                out("q4") _, out("q5") _, out("q6") _, out("q7") _,
                                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                                out("q12") _, out("q13") _, out("q14") _, out("q15") _,
                                options(nostack),
                            );
                        } else {
                            core::arch::asm!(
                                "vmov.i32 q0, #0",
                                "vmov.i32 q1, #0",
                                "vmov.i32 q2, #0",
                                "vmov.i32 q3, #0",
                                "vmov.i32 q4, #0",
                                "vmov.i32 q5, #0",
                                "vmov.i32 q6, #0",
                                "vmov.i32 q7, #0",
                                "2:",
                                "pld [{wp}, #128]",
                                "vld1.8 {{d16, d17}}, [{wp}], {sw}",
                                "vld1.8 {{d18, d19}}, [{wp}], {sw}",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap0}]!",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q0, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q1, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q2, q15",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap1}]!",
                                "vpadal.s16 q3, q13",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q4, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q5, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q6, q15",
                                "subs {rem}, {rem}, #1",
                                "vpadal.s16 q7, q13",
                                "bne 2b",
                                "vpadd.i32 d0, d0, d1",
                                "vpadd.i32 d2, d2, d3",
                                "vpadd.i32 d0, d0, d2",
                                "vpadd.i32 d4, d4, d5",
                                "vpadd.i32 d6, d6, d7",
                                "vpadd.i32 d1, d4, d6",
                                "vst1.32 {{d0, d1}}, [{s0}]",
                                "vpadd.i32 d8, d8, d9",
                                "vpadd.i32 d10, d10, d11",
                                "vpadd.i32 d8, d8, d10",
                                "vpadd.i32 d12, d12, d13",
                                "vpadd.i32 d14, d14, d15",
                                "vpadd.i32 d9, d12, d14",
                                "vst1.32 {{d8, d9}}, [{s1}]",
                                wp = inout(reg) wp0 => _,
                                sw = in(reg) stride_w,
                                ap0 = inout(reg) ap0_init => _,
                                ap1 = inout(reg) ap0_init.add(2 * k) => _,
                                rem = inout(reg) steps => _,
                                s0 = in(reg) s0,
                                s1 = in(reg) s1,
                                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                                out("q4") _, out("q5") _, out("q6") _, out("q7") _,
                                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                                out("q13") _, out("q14") _, out("q15") _,
                                options(nostack),
                            );
                        }
                    } else {
                        let s0 = sums[0].as_mut_ptr();
                        if INT4 {
                            core::arch::asm!(
                                "vmov.i32 q0, #0",
                                "vmov.i32 q1, #0",
                                "vmov.i32 q2, #0",
                                "vmov.i32 q3, #0",
                                "vmov.i8 q12, #0xf0",
                                "2:",
                                "pld [{wp}, #128]",
                                "vld1.8 {{d18, d19}}, [{wp}], {sw}",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap0}]!",
                                "vshl.i8 q8, q9, #4",
                                "vand q9, q9, q12",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q0, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q1, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q2, q15",
                                "subs {rem}, {rem}, #1",
                                "vpadal.s16 q3, q13",
                                "bne 2b",
                                "vpadd.i32 d0, d0, d1",
                                "vpadd.i32 d2, d2, d3",
                                "vpadd.i32 d0, d0, d2",
                                "vpadd.i32 d4, d4, d5",
                                "vpadd.i32 d6, d6, d7",
                                "vpadd.i32 d1, d4, d6",
                                "vst1.32 {{d0, d1}}, [{s0}]",
                                wp = inout(reg) wp0 => _,
                                sw = in(reg) stride_w,
                                ap0 = inout(reg) ap0_init => _,
                                rem = inout(reg) steps => _,
                                s0 = in(reg) s0,
                                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                                out("q12") _, out("q13") _, out("q14") _, out("q15") _,
                                options(nostack),
                            );
                        } else {
                            core::arch::asm!(
                                "vmov.i32 q0, #0",
                                "vmov.i32 q1, #0",
                                "vmov.i32 q2, #0",
                                "vmov.i32 q3, #0",
                                "2:",
                                "pld [{wp}, #128]",
                                "vld1.8 {{d16, d17}}, [{wp}], {sw}",
                                "vld1.8 {{d18, d19}}, [{wp}], {sw}",
                                "vld1.8 {{d20, d21, d22, d23}}, [{ap0}]!",
                                "vmull.s8 q13, d20, d16",
                                "vmull.s8 q14, d20, d17",
                                "vmull.s8 q15, d21, d16",
                                "vmlal.s8 q13, d22, d18",
                                "vmlal.s8 q14, d22, d19",
                                "vmlal.s8 q15, d23, d18",
                                "vpadal.s16 q0, q13",
                                "vmull.s8 q13, d21, d17",
                                "vpadal.s16 q1, q14",
                                "vmlal.s8 q13, d23, d19",
                                "vpadal.s16 q2, q15",
                                "subs {rem}, {rem}, #1",
                                "vpadal.s16 q3, q13",
                                "bne 2b",
                                "vpadd.i32 d0, d0, d1",
                                "vpadd.i32 d2, d2, d3",
                                "vpadd.i32 d0, d0, d2",
                                "vpadd.i32 d4, d4, d5",
                                "vpadd.i32 d6, d6, d7",
                                "vpadd.i32 d1, d4, d6",
                                "vst1.32 {{d0, d1}}, [{s0}]",
                                wp = inout(reg) wp0 => _,
                                sw = in(reg) stride_w,
                                ap0 = inout(reg) ap0_init => _,
                                rem = inout(reg) steps => _,
                                s0 = in(reg) s0,
                                out("q0") _, out("q1") _, out("q2") _, out("q3") _,
                                out("q8") _, out("q9") _, out("q10") _, out("q11") _,
                                out("q13") _, out("q14") _, out("q15") _,
                                options(nostack),
                            );
                        }
                    }
                    let sw0 = *sw.add(c * 8 + 2 * pp);
                    let sw1 = *sw.add(c * 8 + 2 * pp + 1);
                    for r in 0..RP {
                        let sap = sa.add((r * ng + c) * 4);
                        accf[r][pp][0] += sums[r][0] as f32 * (*sap * sw0);
                        accf[r][pp][1] += sums[r][1] as f32 * (*sap.add(1) * sw1);
                        accf[r][pp][2] += sums[r][2] as f32 * (*sap.add(2) * sw0);
                        accf[r][pp][3] += sums[r][3] as f32 * (*sap.add(3) * sw1);
                    }
                }
            }
            for r in 0..RP {
                t[r] = accf[r];
            }
        }
    }
}

#[cfg(all(target_arch = "wasm32", target_feature = "simd128"))]
#[allow(unsafe_code, clippy::needless_range_loop)]
mod wasm {
    use core::arch::wasm32::*;

    /// 2 x 2 block accumulators [r0 o0, r0 o1, r1 o0, r1 o1], one i32x4 each, summed across their lanes at the end.
    #[derive(Clone, Copy)]
    struct Blk(v128, v128, v128, v128);

    impl Blk {
        #[inline(always)]
        fn zero() -> Blk {
            Blk(i32x4_splat(0), i32x4_splat(0), i32x4_splat(0), i32x4_splat(0))
        }
        /// Two 8-k steps: a = [row 0 | row 1], x = the same halves swapped, w = [output 0 | output 1], per step.
        /// Widening multiplies (smull / pmullw), two steps' int16 products added (|a| <= 127, |w| <= 128: no
        /// overflow), then widened pairwise into the int32 sums.
        #[inline(always)]
        fn mac2(&mut self, a0: v128, x0: v128, w0: v128, a1: v128, x1: v128, w1: v128) {
            let d00 = i16x8_add(i16x8_extmul_low_i8x16(a0, w0), i16x8_extmul_low_i8x16(a1, w1));
            let d11 = i16x8_add(i16x8_extmul_high_i8x16(a0, w0), i16x8_extmul_high_i8x16(a1, w1));
            let d10 = i16x8_add(i16x8_extmul_low_i8x16(x0, w0), i16x8_extmul_low_i8x16(x1, w1));
            let d01 = i16x8_add(i16x8_extmul_high_i8x16(x0, w0), i16x8_extmul_high_i8x16(x1, w1));
            self.0 = i32x4_add(self.0, i32x4_extadd_pairwise_i16x8(d00));
            self.1 = i32x4_add(self.1, i32x4_extadd_pairwise_i16x8(d01));
            self.2 = i32x4_add(self.2, i32x4_extadd_pairwise_i16x8(d10));
            self.3 = i32x4_add(self.3, i32x4_extadd_pairwise_i16x8(d11));
        }
        /// [r0 o0, r0 o1, r1 o0, r1 o1] (MMLA_LANES)
        #[inline(always)]
        fn sum(&self) -> v128 {
            let u = i32x4_add(i32x4_shuffle::<0, 4, 2, 6>(self.0, self.1), i32x4_shuffle::<1, 5, 3, 7>(self.0, self.1));
            let v = i32x4_add(i32x4_shuffle::<0, 4, 2, 6>(self.2, self.3), i32x4_shuffle::<1, 5, 3, 7>(self.2, self.3));
            i32x4_add(i32x4_shuffle::<0, 1, 4, 5>(u, v), i32x4_shuffle::<2, 3, 6, 7>(u, v))
        }
    }

    #[inline(always)]
    fn swap(v: v128) -> v128 {
        i64x2_shuffle::<1, 0>(v, v)
    }

    /// int4 on relaxed SIMD: `i32x4.relaxed_dot_i8x16_i7x16_add_s` (sdot / pmaddubsw-like). Its second operand is
    /// exact on every engine only with the top bit clear (0..=127), so the weights go in + 8 (0..=15) and 8 x the sum
    /// of the activations comes off (`sum`). d = [r0 o0, r0 o0, r1 o1, r1 o1] (a: [row 0 | row 1] x w: [output 0 |
    /// output 1], 4-k halves), x = the same with the rows swapped: [r1 o0, r1 o0, r0 o1, r0 o1].
    #[cfg(target_feature = "relaxed-simd")]
    #[derive(Clone, Copy)]
    struct Dot(v128, v128);

    #[cfg(target_feature = "relaxed-simd")]
    impl Dot {
        #[inline(always)]
        fn zero() -> Dot {
            Dot(i32x4_splat(0), i32x4_splat(0))
        }
        #[inline(always)]
        fn mac(&mut self, a: v128, x: v128, w: v128) {
            self.0 = i32x4_relaxed_dot_i8x16_i7x16_add(a, w, self.0);
            self.1 = i32x4_relaxed_dot_i8x16_i7x16_add(x, w, self.1);
        }
        /// [r0 o0, r0 o1, r1 o0, r1 o1] (MMLA_LANES), x 16: the sums with the weights x 16 as `Blk` makes them. sa:
        /// the activations' sums [r0, r0, r1, r1] (4-k halves), the same dot with ones.
        #[inline(always)]
        fn sum(&self, sa: v128) -> v128 {
            let (d, x) = (i32x4_sub(self.0, i32x4_shl(sa, 3)), i32x4_sub(self.1, i32x4_shl(swap(sa), 3)));
            let e = i32x4_shuffle::<0, 2, 4, 6>(d, x); // r0o0 r1o1 r1o0 r0o1 (first halves)
            let o = i32x4_shuffle::<1, 3, 5, 7>(d, x);
            let s = i32x4_add(e, o);
            i32x4_shl(i32x4_shuffle::<0, 3, 2, 1>(s, s), 4)
        }
    }

    #[inline(always)]
    pub(super) fn fmadd(a: v128, b: v128, c: v128) -> v128 {
        #[cfg(target_feature = "relaxed-simd")]
        {
            f32x4_relaxed_madd(a, b, c)
        }
        #[cfg(not(target_feature = "relaxed-simd"))]
        {
            f32x4_add(f32x4_mul(a, b), c)
        }
    }

    #[inline(always)]
    fn hsum(v: v128) -> f32 {
        let s = f32x4_add(v, i32x4_shuffle::<2, 3, 0, 1>(v, v));
        let s = f32x4_add(s, i32x4_shuffle::<1, 0, 3, 2>(s, s));
        f32x4_extract_lane::<0>(s)
    }

    #[inline(always)]
    fn hmax(v: v128) -> f32 {
        let m = f32x4_pmax(v, i32x4_shuffle::<2, 3, 0, 1>(v, v));
        let m = f32x4_pmax(m, i32x4_shuffle::<1, 0, 3, 2>(m, m));
        f32x4_extract_lane::<0>(m)
    }

    /// Vectorized `exp(v)` for 4 floats (clamped to [-126, 126] in log2 domain, degree-5 minimax polynomial).
    #[inline(always)]
    #[allow(clippy::approx_constant)]
    fn exp4(v: v128) -> v128 {
        let t = f32x4_pmax(f32x4_pmin(f32x4_mul(v, f32x4_splat(core::f32::consts::LOG2_E)), f32x4_splat(126.0)), f32x4_splat(-126.0));
        let i = f32x4_floor(t);
        let fr = f32x4_sub(t, i);
        let mut p = f32x4_splat(0.001_333_355);
        for k in [0.009_618_129, 0.055_504_11, 0.240_226_5, 0.693_147_2, 1.0] {
            p = fmadd(p, fr, f32x4_splat(k));
        }
        let pow2 = i32x4_shl(i32x4_add(i32x4_trunc_sat_f32x4(i), i32x4_splat(127)), 23);
        f32x4_mul(pow2, p)
    }

    #[inline(always)]
    pub(super) fn absmax(x: &[f32]) -> f32 {
        // SAFETY: simd128 is enabled; chunks_exact(16) and remainder >= 8 guarantee valid pointers.
        unsafe {
            let mut m0 = f32x4_splat(0.0);
            let mut m1 = m0;
            let mut m2 = m0;
            let mut m3 = m0;
            let mut it = x.chunks_exact(16);
            for c in &mut it {
                let p = c.as_ptr();
                m0 = f32x4_pmax(m0, f32x4_abs(v128_load(p as *const v128)));
                m1 = f32x4_pmax(m1, f32x4_abs(v128_load(p.add(4) as *const v128)));
                m2 = f32x4_pmax(m2, f32x4_abs(v128_load(p.add(8) as *const v128)));
                m3 = f32x4_pmax(m3, f32x4_abs(v128_load(p.add(12) as *const v128)));
            }
            let rem = it.remainder();
            if rem.len() >= 8 {
                let p = rem.as_ptr();
                m0 = f32x4_pmax(m0, f32x4_abs(v128_load(p as *const v128)));
                m1 = f32x4_pmax(m1, f32x4_abs(v128_load(p.add(4) as *const v128)));
            }
            hmax(f32x4_pmax(f32x4_pmax(m0, m1), f32x4_pmax(m2, m3)))
        }
    }

    #[inline(always)]
    pub(super) fn quant8(x: &[f32], inv: f32, out: &mut [i8]) {
        assert!(x.len() >= 8 && out.len() >= 8);
        // SAFETY: simd128 is enabled; x and out hold at least 8 elements (asserted).
        unsafe {
            let v = f32x4_splat(inv);
            let half = f32x4_splat(0.5);
            let sign = i32x4_splat(i32::MIN);
            let x0 = f32x4_mul(v128_load(x.as_ptr() as *const v128), v);
            let x1 = f32x4_mul(v128_load(x.as_ptr().add(4) as *const v128), v);
            let r0 = i32x4_trunc_sat_f32x4(f32x4_add(x0, v128_or(v128_and(x0, sign), half)));
            let r1 = i32x4_trunc_sat_f32x4(f32x4_add(x1, v128_or(v128_and(x1, sign), half)));
            let i16s = i16x8_narrow_i32x4(r0, r1);
            let i8s = i8x16_narrow_i16x8(i16s, i16s);
            v128_store64_lane::<0>(i8s, out.as_mut_ptr() as *mut u64);
        }
    }

    #[allow(clippy::approx_constant)]
    pub(super) fn swoosh_affine4(x: &mut [f32], a: f32, b: f32, shift: f32, c: f32) {
        // SAFETY: simd128 is enabled; all accesses are within x's bounds.
        unsafe {
            let v_a = f32x4_splat(a);
            let v_b = f32x4_splat(b);
            let v_shift = f32x4_splat(shift);
            let v_nc = f32x4_splat(-c);
            let v_n008 = f32x4_splat(-0.08);
            let v_zero = f32x4_splat(0.0);
            let v_one = f32x4_splat(1.0);
            let v_half = f32x4_splat(0.5);
            let v_two = f32x4_splat(2.0);
            let v_ln2 = f32x4_splat(core::f32::consts::LN_2);
            let mut p = x.as_mut_ptr();
            let end = p.add(x.len());
            while p < end {
                let v0 = v128_load(p as *const v128);
                let y = f32x4_sub(f32x4_mul(v_b, v0), v_shift);
                let e = exp4(f32x4_neg(f32x4_abs(y)));
                // ln(1 + e) for e in [0, 1]: degree-5 minimax polynomial on e / (2 + e) or direct Horner on e
                // Same Padé/rational-free 5-term ln1p via u = e / (2 + e) -> 2*u*(1 + u^2/3 + u^4/5)
                let u = f32x4_div(e, f32x4_add(v_two, e));
                let u2 = f32x4_mul(u, u);
                let poly = fmadd(u2, fmadd(u2, f32x4_splat(0.2), f32x4_splat(1.0 / 3.0)), v_one);
                let ln1p = f32x4_mul(f32x4_mul(v_two, u), poly);
                let _ = (v_half, v_ln2);
                let sp = f32x4_add(f32x4_pmax(y, v_zero), ln1p);
                let res = fmadd(v_n008, v0, fmadd(v_a, sp, v_nc));
                v128_store(p as *mut v128, res);
                p = p.add(4);
            }
        }
    }

    pub(super) fn logistic4(x: &mut [f32], mul_x: bool) {
        // SAFETY: simd128 is enabled; all accesses are within x's bounds.
        unsafe {
            let v_one = f32x4_splat(1.0);
            let mut p = x.as_mut_ptr();
            let end = p.add(x.len());
            while p < end {
                let v0 = v128_load(p as *const v128);
                let e = exp4(f32x4_neg(v0));
                let num = if mul_x { v0 } else { v_one };
                v128_store(p as *mut v128, f32x4_div(num, f32x4_add(v_one, e)));
                p = p.add(4);
            }
        }
    }

    pub(super) fn dec_conv_g4(w: &[f32], rows: &[f32], d: usize, k1: usize, out: &mut [f32]) {
        // SAFETY: simd128 is enabled; slice lengths were asserted by caller.
        unsafe {
            let zero = f32x4_splat(0.0);
            let ng = d / 4;
            let wp0 = w.as_ptr();
            let rp0 = rows.as_ptr();
            let op = out.as_mut_ptr();
            for g in 0..ng {
                let mut acc = zero;
                let mut wp = wp0.add(g * k1 * 16);
                let mut rp = rp0.add(g * 4);
                for _ in 0..k1 {
                    let x0 = f32x4_splat(*rp);
                    let x1 = f32x4_splat(*rp.add(1));
                    let x2 = f32x4_splat(*rp.add(2));
                    let x3 = f32x4_splat(*rp.add(3));
                    acc = fmadd(v128_load(wp as *const v128), x0, acc);
                    acc = fmadd(v128_load(wp.add(4) as *const v128), x1, acc);
                    acc = fmadd(v128_load(wp.add(8) as *const v128), x2, acc);
                    acc = fmadd(v128_load(wp.add(12) as *const v128), x3, acc);
                    wp = wp.add(16);
                    rp = rp.add(d);
                }
                v128_store(op.add(g * 4) as *mut v128, f32x4_pmax(acc, zero));
            }
        }
    }

    pub(super) fn softmax_inplace(x: &mut [f32]) {
        // SAFETY: simd128 is enabled; all accesses stay within x's bounds.
        unsafe {
            let n = x.len();
            let n8 = n / 8 * 8;
            let ptr = x.as_mut_ptr();
            let mut m0 = f32x4_splat(f32::MIN);
            let mut m1 = m0;
            let mut p = ptr;
            let end8 = ptr.add(n8);
            while p < end8 {
                m0 = f32x4_pmax(m0, v128_load(p as *const v128));
                m1 = f32x4_pmax(m1, v128_load(p.add(4) as *const v128));
                p = p.add(8);
            }
            let mut max = hmax(f32x4_pmax(m0, m1));
            for &v in &x[n8..] {
                if v > max {
                    max = v;
                }
            }
            let v_max = f32x4_splat(max);
            let mut s0 = f32x4_splat(0.0);
            let mut s1 = s0;
            p = ptr;
            while p < end8 {
                let e0 = exp4(f32x4_sub(v128_load(p as *const v128), v_max));
                let e1 = exp4(f32x4_sub(v128_load(p.add(4) as *const v128), v_max));
                v128_store(p as *mut v128, e0);
                v128_store(p.add(4) as *mut v128, e1);
                s0 = f32x4_add(s0, e0);
                s1 = f32x4_add(s1, e1);
                p = p.add(8);
            }
            let mut sum = hsum(f32x4_add(s0, s1));
            for v in &mut x[n8..] {
                let e = super::exp(*v - max);
                *v = e;
                sum += e;
            }
            let inv = 1.0 / sum;
            let v_inv = f32x4_splat(inv);
            p = ptr;
            while p < end8 {
                v128_store(p as *mut v128, f32x4_mul(v128_load(p as *const v128), v_inv));
                v128_store(p.add(4) as *mut v128, f32x4_mul(v128_load(p.add(4) as *const v128), v_inv));
                p = p.add(8);
            }
            for v in &mut x[n8..] {
                *v *= inv;
            }
        }
    }

    #[allow(clippy::approx_constant)]
    pub(super) fn gelu_inplace(x: &mut [f32]) {
        // SAFETY: simd128 is enabled; all accesses stay within x's bounds.
        unsafe {
            let n = x.len();
            let n4 = n / 4 * 4;
            let ptr = x.as_mut_ptr();
            let v_inv_sqrt2 = f32x4_splat(core::f32::consts::FRAC_1_SQRT_2);
            let v_p = f32x4_splat(0.327_591_1);
            let v_one = f32x4_splat(1.0);
            let v_half = f32x4_splat(0.5);
            let v_sign = i32x4_splat(i32::MIN);
            let mut p = ptr;
            let end4 = ptr.add(n4);
            while p < end4 {
                let v0 = v128_load(p as *const v128);
                let z = f32x4_mul(v0, v_inv_sqrt2);
                let az = f32x4_abs(z);
                let t = f32x4_div(v_one, fmadd(v_p, az, v_one));
                let mut poly = f32x4_splat(1.061_405_4);
                for k in [-1.453_152, 1.421_413_7, -0.284_496_74, 0.254_829_6] {
                    poly = fmadd(poly, t, f32x4_splat(k));
                }
                poly = f32x4_mul(poly, t);
                let e = exp4(f32x4_neg(f32x4_mul(az, az)));
                let erf_abs = f32x4_sub(v_one, f32x4_mul(poly, e));
                let erf = v128_or(erf_abs, v128_and(v0, v_sign));
                v128_store(p as *mut v128, f32x4_mul(f32x4_mul(v_half, v0), f32x4_add(v_one, erf)));
                p = p.add(4);
            }
            for v in &mut x[n4..] {
                let z = *v * core::f32::consts::FRAC_1_SQRT_2;
                let az = z.abs();
                let t = 1.0 / (1.0 + 0.327_591_1 * az);
                let poly = ((((1.061_405_4 * t - 1.453_152) * t + 1.421_413_7) * t - 0.284_496_74) * t + 0.254_829_6) * t;
                let erf = (1.0 - poly * super::exp(-az * az)).copysign(z);
                *v = 0.5 * *v * (1.0 + erf);
            }
        }
    }

    #[inline(always)]
    pub(super) fn sum_sq(x: &[f32]) -> f32 {
        // SAFETY: simd128 is enabled; all accesses stay within x's bounds.
        unsafe {
            let n = x.len();
            let n16 = n / 16 * 16;
            let mut p = x.as_ptr();
            let end16 = p.add(n16);
            let mut s0 = f32x4_splat(0.0);
            let mut s1 = s0;
            let mut s2 = s0;
            let mut s3 = s0;
            while p < end16 {
                let v0 = v128_load(p as *const v128);
                let v1 = v128_load(p.add(4) as *const v128);
                let v2 = v128_load(p.add(8) as *const v128);
                let v3 = v128_load(p.add(12) as *const v128);
                s0 = fmadd(v0, v0, s0);
                s1 = fmadd(v1, v1, s1);
                s2 = fmadd(v2, v2, s2);
                s3 = fmadd(v3, v3, s3);
                p = p.add(16);
            }
            let mut sum = hsum(f32x4_add(f32x4_add(s0, s1), f32x4_add(s2, s3)));
            for &v in &x[n16..] {
                sum += v * v;
            }
            sum
        }
    }

    #[inline(always)]
    pub(super) fn sum_diff_sq(x: &[f32], b: &[f32]) -> f32 {
        // SAFETY: simd128 is enabled; x and b have identical length (asserted by caller).
        unsafe {
            let n = x.len();
            let n16 = n / 16 * 16;
            let mut xp = x.as_ptr();
            let mut bp = b.as_ptr();
            let end16 = xp.add(n16);
            let mut s0 = f32x4_splat(0.0);
            let mut s1 = s0;
            let mut s2 = s0;
            let mut s3 = s0;
            while xp < end16 {
                let d0 = f32x4_sub(v128_load(xp as *const v128), v128_load(bp as *const v128));
                let d1 = f32x4_sub(v128_load(xp.add(4) as *const v128), v128_load(bp.add(4) as *const v128));
                let d2 = f32x4_sub(v128_load(xp.add(8) as *const v128), v128_load(bp.add(8) as *const v128));
                let d3 = f32x4_sub(v128_load(xp.add(12) as *const v128), v128_load(bp.add(12) as *const v128));
                s0 = fmadd(d0, d0, s0);
                s1 = fmadd(d1, d1, s1);
                s2 = fmadd(d2, d2, s2);
                s3 = fmadd(d3, d3, s3);
                xp = xp.add(16);
                bp = bp.add(16);
            }
            let mut sum = hsum(f32x4_add(f32x4_add(s0, s1), f32x4_add(s2, s3)));
            for (&v, &bv) in x[n16..].iter().zip(&b[n16..]) {
                let d = v - bv;
                sum += d * d;
            }
            sum
        }
    }

    pub(super) fn layer_norm_inplace(x: &mut [f32], d: usize, inv_d: f32, w: &[f32], b: &[f32]) {
        // SAFETY: simd128 is enabled; w.len() == d && b.len() == d asserted by caller.
        unsafe {
            let d8 = d / 8 * 8;
            let wp0 = w.as_ptr();
            let bp0 = b.as_ptr();
            for r in x.chunks_exact_mut(d) {
                let rp = r.as_mut_ptr();
                let mut s0 = f32x4_splat(0.0);
                let mut s1 = s0;
                let mut p = rp as *const f32;
                let end8 = p.add(d8);
                while p < end8 {
                    s0 = f32x4_add(s0, v128_load(p as *const v128));
                    s1 = f32x4_add(s1, v128_load(p.add(4) as *const v128));
                    p = p.add(8);
                }
                let mut sum = hsum(f32x4_add(s0, s1));
                for &v in &r[d8..] {
                    sum += v;
                }
                let mean = sum * inv_d;
                let v_mean = f32x4_splat(mean);
                let mut q0 = f32x4_splat(0.0);
                let mut q1 = q0;
                p = rp as *const f32;
                while p < end8 {
                    let a0 = f32x4_sub(v128_load(p as *const v128), v_mean);
                    let a1 = f32x4_sub(v128_load(p.add(4) as *const v128), v_mean);
                    q0 = fmadd(a0, a0, q0);
                    q1 = fmadd(a1, a1, q1);
                    p = p.add(8);
                }
                let mut var = hsum(f32x4_add(q0, q1));
                for &v in &r[d8..] {
                    let a = v - mean;
                    var += a * a;
                }
                let inv = 1.0 / (var * inv_d + 1e-5).sqrt();
                let v_inv = f32x4_splat(inv);
                let mut mp = rp;
                let mut wp = wp0;
                let mut bp = bp0;
                let end8m = rp.add(d8);
                while mp < end8m {
                    let n0 = f32x4_mul(f32x4_sub(v128_load(mp as *const v128), v_mean), v_inv);
                    let n1 = f32x4_mul(f32x4_sub(v128_load(mp.add(4) as *const v128), v_mean), v_inv);
                    v128_store(mp as *mut v128, fmadd(n0, v128_load(wp as *const v128), v128_load(bp as *const v128)));
                    v128_store(mp.add(4) as *mut v128, fmadd(n1, v128_load(wp.add(4) as *const v128), v128_load(bp.add(4) as *const v128)));
                    mp = mp.add(8);
                    wp = wp.add(8);
                    bp = bp.add(8);
                }
                for j in d8..d {
                    r[j] = (r[j] - mean) * inv * w[j] + b[j];
                }
            }
        }
    }

    /// wasm SIMD128 kernel: one row pair x two output pairs (or 2 row pairs x 2 output pairs on relaxed-simd INT4,
    /// amortizing weight loads and nibble unpacks over 4 rows), 16 k per iteration.
    pub unsafe fn tile<const RP: usize, const INT4: bool>(a: *const i8, sa: *const f32, w: *const u8, sw: *const f32, k: usize, g: usize, t: &mut [[[f32; 4]; 4]; super::RPMAX]) {
        let ng = k / g;
        let mask = i8x16_splat(0xf0u8 as i8);
        // SAFETY: the caller (`tile`) guarantees RP row pairs of 2k activations and ng x 4 scales each, and a panel.
        unsafe {
            #[cfg(target_feature = "relaxed-simd")]
            if INT4 && RP == 2 {
                let (m0f, m08, one) = (i8x16_splat(0x0f), i8x16_splat(8), i8x16_splat(1));
                let (ap0, ap1) = (a, a.add(2 * k));
                let (sap0, sap1) = (sa, sa.add(ng * 4));
                for half in 0..2 {
                    let wp = w.add(32 * half);
                    let (mut f00, mut f01) = (f32x4_splat(0.0), f32x4_splat(0.0));
                    let (mut f10, mut f11) = (f32x4_splat(0.0), f32x4_splat(0.0));
                    for c in 0..ng {
                        let (mut d00, mut d01, mut as0) = (Dot::zero(), Dot::zero(), i32x4_splat(0));
                        let (mut d10, mut d11, mut as1) = (Dot::zero(), Dot::zero(), i32x4_splat(0));
                        let mut kk = c * g;
                        while kk < (c + 1) * g {
                            let (v0, v1) = (v128_load(wp.add(kk * 4) as *const v128), v128_load(wp.add(kk * 4 + 16) as *const v128));
                            let (w0l, w0h) = (v128_xor(v128_and(v0, m0f), m08), v128_xor(u8x16_shr(v0, 4), m08));
                            let (w1l, w1h) = (v128_xor(v128_and(v1, m0f), m08), v128_xor(u8x16_shr(v1, 4), m08));
                            let (a0, a1) = (v128_load(ap0.add(kk * 2) as *const v128), v128_load(ap0.add(kk * 2 + 16) as *const v128));
                            let (x0, x1) = (swap(a0), swap(a1));
                            as0 = i32x4_relaxed_dot_i8x16_i7x16_add(a1, one, i32x4_relaxed_dot_i8x16_i7x16_add(a0, one, as0));
                            d00.mac(a0, x0, w0l);
                            d00.mac(a1, x1, w0h);
                            d01.mac(a0, x0, w1l);
                            d01.mac(a1, x1, w1h);
                            let (b0, b1) = (v128_load(ap1.add(kk * 2) as *const v128), v128_load(ap1.add(kk * 2 + 16) as *const v128));
                            let (y0, y1) = (swap(b0), swap(b1));
                            as1 = i32x4_relaxed_dot_i8x16_i7x16_add(b1, one, i32x4_relaxed_dot_i8x16_i7x16_add(b0, one, as1));
                            d10.mac(b0, y0, w0l);
                            d10.mac(b1, y1, w0h);
                            d11.mac(b0, y0, w1l);
                            d11.mac(b1, y1, w1h);
                            kk += 16;
                        }
                        let sw0 = v128_load64_splat(sw.add(c * 8 + 4 * half) as *const u64);
                        let sw1 = v128_load64_splat(sw.add(c * 8 + 4 * half + 2) as *const u64);
                        let sav0 = v128_load(sap0.add(c * 4) as *const v128);
                        f00 = fmadd(f32x4_convert_i32x4(d00.sum(as0)), f32x4_mul(sav0, sw0), f00);
                        f01 = fmadd(f32x4_convert_i32x4(d01.sum(as0)), f32x4_mul(sav0, sw1), f01);
                        let sav1 = v128_load(sap1.add(c * 4) as *const v128);
                        f10 = fmadd(f32x4_convert_i32x4(d10.sum(as1)), f32x4_mul(sav1, sw0), f10);
                        f11 = fmadd(f32x4_convert_i32x4(d11.sum(as1)), f32x4_mul(sav1, sw1), f11);
                    }
                    v128_store(t[0][2 * half].as_mut_ptr() as *mut v128, f00);
                    v128_store(t[0][2 * half + 1].as_mut_ptr() as *mut v128, f01);
                    v128_store(t[1][2 * half].as_mut_ptr() as *mut v128, f10);
                    v128_store(t[1][2 * half + 1].as_mut_ptr() as *mut v128, f11);
                }
                return;
            }
            for r in 0..RP {
                let (a, sa) = (a.add(r * 2 * k), sa.add(r * ng * 4));
                for half in 0..2 {
                    let w = w.add(32 * half);
                    let (mut f0, mut f1) = (f32x4_splat(0.0), f32x4_splat(0.0));
                    for c in 0..ng {
                        #[cfg(target_feature = "relaxed-simd")]
                        if INT4 {
                            let (mut d0, mut d1, mut asum) = (Dot::zero(), Dot::zero(), i32x4_splat(0));
                            let (m0f, m08, one) = (i8x16_splat(0x0f), i8x16_splat(8), i8x16_splat(1));
                            let mut kk = c * g;
                            while kk < (c + 1) * g {
                                let (a0, a1) = (v128_load(a.add(kk * 2) as *const v128), v128_load(a.add(kk * 2 + 16) as *const v128));
                                let (x0, x1) = (swap(a0), swap(a1));
                                asum = i32x4_relaxed_dot_i8x16_i7x16_add(a1, one, i32x4_relaxed_dot_i8x16_i7x16_add(a0, one, asum));
                                let (v0, v1) = (v128_load(w.add(kk * 4) as *const v128), v128_load(w.add(kk * 4 + 16) as *const v128));
                                // low nibbles (k .. k + 8), high nibbles (k + 8 .. k + 16): two's complement + 8
                                d0.mac(a0, x0, v128_xor(v128_and(v0, m0f), m08));
                                d0.mac(a1, x1, v128_xor(u8x16_shr(v0, 4), m08));
                                d1.mac(a0, x0, v128_xor(v128_and(v1, m0f), m08));
                                d1.mac(a1, x1, v128_xor(u8x16_shr(v1, 4), m08));
                                kk += 16;
                            }
                            let sav = v128_load(sa.add(c * 4) as *const v128);
                            let s0 = f32x4_mul(sav, v128_load64_splat(sw.add(c * 8 + 4 * half) as *const u64));
                            let s1 = f32x4_mul(sav, v128_load64_splat(sw.add(c * 8 + 4 * half + 2) as *const u64));
                            f0 = f32x4_add(f0, f32x4_mul(f32x4_convert_i32x4(d0.sum(asum)), s0));
                            f1 = f32x4_add(f1, f32x4_mul(f32x4_convert_i32x4(d1.sum(asum)), s1));
                            continue;
                        }
                        let (mut b0, mut b1) = (Blk::zero(), Blk::zero());
                        let mut kk = c * g;
                        while kk < (c + 1) * g {
                            let (a0, a1) = (v128_load(a.add(kk * 2) as *const v128), v128_load(a.add(kk * 2 + 16) as *const v128));
                            let (x0, x1) = (swap(a0), swap(a1));
                            if INT4 {
                                let (v0, v1) = (v128_load(w.add(kk * 4) as *const v128), v128_load(w.add(kk * 4 + 16) as *const v128));
                                b0.mac2(a0, x0, i8x16_shl(v0, 4), a1, x1, v128_and(v0, mask));
                                b1.mac2(a0, x0, i8x16_shl(v1, 4), a1, x1, v128_and(v1, mask));
                            } else {
                                let wp = w.add(kk * 8);
                                b0.mac2(a0, x0, v128_load(wp as *const v128), a1, x1, v128_load(wp.add(64) as *const v128));
                                b1.mac2(a0, x0, v128_load(wp.add(16) as *const v128), a1, x1, v128_load(wp.add(80) as *const v128));
                            }
                            kk += 16;
                        }
                        let sav = v128_load(sa.add(c * 4) as *const v128);
                        let s0 = f32x4_mul(sav, v128_load64_splat(sw.add(c * 8 + 4 * half) as *const u64));
                        let s1 = f32x4_mul(sav, v128_load64_splat(sw.add(c * 8 + 4 * half + 2) as *const u64));
                        f0 = f32x4_add(f0, f32x4_mul(f32x4_convert_i32x4(b0.sum()), s0));
                        f1 = f32x4_add(f1, f32x4_mul(f32x4_convert_i32x4(b1.sum()), s1));
                    }
                    v128_store(t[r][2 * half].as_mut_ptr() as *mut v128, f0);
                    v128_store(t[r][2 * half + 1].as_mut_ptr() as *mut v128, f1);
                }
            }
        }
    }
}

impl Panels for Quant {
    fn n(&self) -> usize {
        self.n
    }
    fn k(&self) -> usize {
        self.k
    }
    fn panel<'s>(&'s self, jp: usize, scratch: &'s mut [f32]) -> &'s [f32] {
        const { assert!(NR == 16) };
        let (k, g) = (self.k, self.group);
        if self.lay != Lay::Pair {
            // another layout (met here only when the path is forced to f32, and in tests): weight by weight
            let j0 = jp * NR;
            let cols = NR.min(self.n - j0);
            if cols < NR {
                scratch.fill(0.0);
            }
            for l in 0..cols {
                for p in 0..k {
                    let (q, s) = self.at(j0 + l, p);
                    scratch[p * NR + l] = q as f32 * s;
                }
            }
            return scratch;
        }
        let (ng, pb) = (k / g, self.panel_bytes());
        // f32 panel jp (16 columns) = integer panels 2jp, 2jp + 1 (8 outputs each); a missing second one is zeros
        for h in 0..2 {
            let jq = 2 * jp + h;
            if jq >= self.n.div_ceil(8) {
                scratch[..k * NR].chunks_exact_mut(NR).for_each(|r| r[8..].fill(0.0));
                continue;
            }
            widen8(self.int4, &self.w[jq * pb..(jq + 1) * pb], &self.s[jq * ng * 8..(jq + 1) * ng * 8], k, g, &mut scratch[..k * NR], 8 * h);
        }
        scratch
    }
}

/// One integer panel (8 outputs) widened to f32 (q * scale, as the integer kernels see them) into columns c0..c0 + 8
/// of a k x NR panel.
#[inline(always)]
fn widen8(int4: bool, w: &[u8], s: &[f32], k: usize, g: usize, out: &mut [f32], c0: usize) {
    assert!(w.len() >= k * if int4 { 4 } else { 8 } && s.len() >= k / g * 8 && out.len() >= k * NR && c0 + 8 <= NR);
    #[cfg(target_arch = "x86_64")]
    if x86() >= X86::Avx2 {
        #[allow(unsafe_code)]
        // SAFETY: AVX2 detected (`x86`); the slices hold what was asserted above.
        unsafe { x86::widen8(int4, w, s, k, g, out, c0) };
        return;
    }
    widen8_plain(int4, w, s, k, g, out, c0);
}

#[inline(always)]
fn widen8_plain(int4: bool, w: &[u8], s: &[f32], k: usize, g: usize, out: &mut [f32], c0: usize) {
    // per block of 64 bytes: 8 (int8) or 16 (int4) k-steps of the 8 outputs
    let ks = if int4 { 16 } else { 8 };
    for (b, blk) in w[..k / ks * 64].chunks_exact(64).enumerate() {
        let k0 = b * ks;
        let sc: &[f32; 8] = s[k0 / g * 8..k0 / g * 8 + 8].try_into().unwrap();
        for i in 0..8 {
            let byte = |o: usize| blk[(o / 2) * 16 + (o % 2) * 8 + i];
            if int4 {
                let lo = &mut out[(k0 + i) * NR + c0..(k0 + i) * NR + c0 + 8];
                for o in 0..8 {
                    lo[o] = ((byte(o) << 4) as i8) as f32 * sc[o];
                }
                let hi = &mut out[(k0 + 8 + i) * NR + c0..(k0 + 8 + i) * NR + c0 + 8];
                for o in 0..8 {
                    hi[o] = ((byte(o) & 0xf0) as i8) as f32 * sc[o];
                }
            } else {
                let r = &mut out[(k0 + i) * NR + c0..(k0 + i) * NR + c0 + 8];
                for o in 0..8 {
                    r[o] = (byte(o) as i8) as f32 * sc[o];
                }
            }
        }
    }
}

/// int8 weights with one scale per output row, multiplied in f32: a quarter of the memory of `Packed`. Many rows: each
/// weight widened to q * scale (the dequantized f32 matrix, same results as `Packed`); few rows (decoding): the sums of
/// a * q scaled once per output (equal up to float rounding). For layers where activation
/// quantization would cost accuracy (the joiner's output, the front end's projection).
pub struct QuantF {
    pub n: usize,
    pub k: usize,
    q: Vec<i8>,  // ceil(n / NR) panels x k x NR (k-major, as `Packed`)
    s: Vec<f32>, // ceil(n / NR) * NR
    /// The weights for the integer kernels instead (then `q`, `s` are empty): see `QuantF::new`.
    wide: Option<Quant>,
    /// The same for x86-64: see `QuantF::logits`.
    #[cfg(target_arch = "x86_64")]
    pairs: Option<x86_int::Pairs>,
}

impl QuantF {
    /// On aarch64 with an integer kernel (`path`), the product runs on it with the activations at 16-bit precision
    /// (`Quant::gemm_wide`: within ~1e-4 of the f32 product relative to the row's largest term, 3-7x faster) and the
    /// weights are stored for it alone.
    pub fn new(n: usize, k: usize, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize) -> f32) -> QuantF {
        let int = (cfg!(target_arch = "aarch64") || cfg!(all(target_arch = "arm", any(target_os = "android", target_os = "linux"))))
            && matches!(path(), Path::Neon | Path::Dot | Path::Mmla)
            && k % 16 == 0;
        QuantF::new_as(n, k, int, code, scale)
    }

    /// `wide`: for the integer kernels (see `new`); else multiplied in f32.
    fn new_as(n: usize, k: usize, wide: bool, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize) -> f32) -> QuantF {
        if wide {
            let wide = Some(Quant::new(n, k, k, false, code, |j, _| scale(j)));
            return QuantF {
                n,
                k,
                q: Vec::new(),
                s: Vec::new(),
                wide,
                #[cfg(target_arch = "x86_64")]
                pairs: None,
            };
        }
        let mut q = vec![0i8; n.div_ceil(NR) * k * NR];
        let mut s = vec![0f32; n.div_ceil(NR) * NR];
        for j in 0..n {
            let (panel, l) = (j / NR, j % NR);
            for (p, to) in q[panel * k * NR..(panel + 1) * k * NR].as_chunks_mut::<NR>().0.iter_mut().enumerate() {
                to[l] = code(j, p);
            }
            s[j] = scale(j);
        }
        QuantF {
            n,
            k,
            q,
            s,
            wide: None,
            #[cfg(target_arch = "x86_64")]
            pairs: None,
        }
    }

    /// `new` for the joiner's output, most of the work of a search. On x86-64 with AVX2 too the activations are
    /// rounded to 16 bits and the sums made of integers (`x86_int::Pairs`): 2-3 times as fast as in f32.
    pub fn logits(n: usize, k: usize, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize) -> f32) -> QuantF {
        #[cfg(target_arch = "x86_64")]
        if x86_int::Pairs::fits(k) {
            let pairs = Some(x86_int::Pairs::new(n, k, code, scale));
            return QuantF { n, k, q: Vec::new(), s: Vec::new(), wide: None, pairs };
        }
        QuantF::new(n, k, code, scale)
    }

    /// The product with `pairs`: groups of panels, one task each when worth it.
    #[cfg(target_arch = "x86_64")]
    fn gemm_pairs(&self, w: &x86_int::Pairs, a: &[f32], m: usize, bias: Option<&[f32]>) -> Vec<f32> {
        let (n, np, work) = (self.n, w.panels(), m * self.n * self.k);
        let act = x86_int::Act16::new(&a[..m * self.k], self.k);
        let mut out = crate::pool::any(m * n); // every value is written
        let t = crate::par::threads();
        if t < 2 || work < crate::par::MIN_WORK {
            vector(#[inline(always)] || w.mul(&act, bias, 0, np, &mut out, n));
            return out;
        }
        let pg = np.div_ceil(2 * t);
        let parts = crate::par::map(np.div_ceil(pg), work, |g| {
            let (jp0, jp1) = (g * pg, (g * pg + pg).min(np));
            let cols = (jp1 * NR).min(n) - jp0 * NR;
            let mut o = vec![0f32; m * cols];
            vector(#[inline(always)] || w.mul(&act, bias, jp0, jp1, &mut o, cols));
            o
        });
        for (g, o) in parts.iter().enumerate() {
            let cols = o.len() / m;
            for (o, to) in o.chunks_exact(cols).zip(out.chunks_exact_mut(n)) {
                to[g * pg * NR..][..cols].copy_from_slice(o);
            }
        }
        out
    }

    fn gemm(&self, a: &[f32], m: usize, bias: Option<&[f32]>) -> Vec<f32> {
        crate::prof::prof!("mul: int8 x f32");
        assert!(a.len() >= m * self.k);
        if let Some(w) = &self.wide {
            return w.gemm_wide(a, m, bias);
        }
        #[cfg(target_arch = "x86_64")]
        if let Some(w) = &self.pairs {
            return self.gemm_pairs(w, a, m, bias);
        }
        let mut out = vec![0.0; m * self.n];
        if m <= 8 {
            // few rows (decoding): widen in registers instead of a scratch panel per call; groups of panels are
            // independent (one task each when worth it), each into its own columns
            let (n, k) = (self.n, self.k);
            let np = n.div_ceil(NR);
            const PG: usize = 8; // panels per task
            let cols = crate::par::map(np.div_ceil(PG), m * n * k, |grp| {
                let (jp0, jp1) = (grp * PG, (grp * PG + PG).min(np));
                let w = (jp1 - jp0) * NR;
                let mut o = vec![0f32; m * w];
                #[cfg(target_arch = "x86_64")]
                {
                    #[target_feature(enable = "avx")]
                    fn avx(q: &QuantF, a: &[f32], m: usize, bias: Option<&[f32]>, jp0: usize, jp1: usize, o: &mut [f32]) {
                        q.panels_small(a, m, bias, jp0, jp1, o)
                    }
                    #[target_feature(enable = "avx2,fma")]
                    fn avx2(q: &QuantF, a: &[f32], m: usize, bias: Option<&[f32]>, jp0: usize, jp1: usize, o: &mut [f32]) {
                        q.panels_small(a, m, bias, jp0, jp1, o)
                    }
                    #[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma")]
                    fn avx512(q: &QuantF, a: &[f32], m: usize, bias: Option<&[f32]>, jp0: usize, jp1: usize, o: &mut [f32]) {
                        q.panels_small(a, m, bias, jp0, jp1, o)
                    }
                    #[allow(unsafe_code)]
                    // SAFETY: the level was detected on this CPU (`x86`).
                    match x86() {
                        X86::Avx512 => unsafe { avx512(self, a, m, bias, jp0, jp1, &mut o) },
                        X86::Avx2 => unsafe { avx2(self, a, m, bias, jp0, jp1, &mut o) },
                        X86::Avx => unsafe { avx(self, a, m, bias, jp0, jp1, &mut o) },
                        X86::Ssse3 | X86::Sse2 => self.panels_small(a, m, bias, jp0, jp1, &mut o),
                    }
                }
                #[cfg(not(target_arch = "x86_64"))]
                self.panels_small(a, m, bias, jp0, jp1, &mut o);
                o
            });
            for (grp, o) in cols.iter().enumerate() {
                let j0 = grp * PG * NR;
                let w = o.len() / m;
                let c = w.min(n - j0);
                for r in 0..m {
                    out[r * n + j0..r * n + j0 + c].copy_from_slice(&o[r * w..r * w + c]);
                }
            }
            return out;
        }
        blocked(&a[..m * self.k], self, bias, &mut out);
        out
    }
}

/// `kernel_q8` written for auto-vectorization (wasm SIMD128, SSE): b = q * scale per weight, then the same sums.
#[cfg(not(target_arch = "aarch64"))]
#[inline(always)]
fn kernel_q8<const R: usize>(a: &[f32], k: usize, panel: &[i8], sc: &[f32; NR], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    let rows: [&[f32]; R] = core::array::from_fn(|r| &a[r * k..(r + 1) * k]);
    let mut acc = [[0f32; NR]; R];
    for (p, q) in panel[..k * NR].chunks_exact(NR).enumerate() {
        let mut b = [0f32; NR];
        for l in 0..NR {
            b[l] = q[l] as f32;
        }
        for r in 0..R {
            let x = rows[r][p];
            for l in 0..NR {
                acc[r][l] += x * b[l];
            }
        }
    }
    // the column scales once, at the end
    for r in 0..R {
        for l in 0..NR {
            out[r][l] = init[l] + acc[r][l] * sc[l];
        }
    }
}

/// `kernel` with the panel widened in registers: b = (int8 -> f32) * scale, then the same fused multiply-adds.
#[cfg(target_arch = "aarch64")]
#[inline(always)]
#[allow(unsafe_code)]
fn kernel_q8<const R: usize>(a: &[f32], k: usize, panel: &[i8], sc: &[f32; NR], init: &[f32; NR], out: &mut [[f32; NR]; R]) {
    use core::arch::aarch64::*;
    assert!(a.len() >= R * k && panel.len() >= k * NR);
    // SAFETY: NEON is mandatory on aarch64; reads stay inside the slices checked above.
    unsafe {
        let ip = init.as_ptr();
        let start: [float32x4_t; 4] = [vld1q_f32(ip), vld1q_f32(ip.add(4)), vld1q_f32(ip.add(8)), vld1q_f32(ip.add(12))];
        let s: [float32x4_t; 4] = core::array::from_fn(|j| vld1q_f32(sc.as_ptr().add(4 * j)));
        let mut acc = [[vdupq_n_f32(0.0); 4]; R];
        let (ap, bp) = (a.as_ptr(), panel.as_ptr());
        for p in 0..k {
            let q = vld1q_s8(bp.add(p * NR));
            let (lo, hi) = (vmovl_s8(vget_low_s8(q)), vmovl_high_s8(q));
            let b = [
                vcvtq_f32_s32(vmovl_s16(vget_low_s16(lo))),
                vcvtq_f32_s32(vmovl_high_s16(lo)),
                vcvtq_f32_s32(vmovl_s16(vget_low_s16(hi))),
                vcvtq_f32_s32(vmovl_high_s16(hi)),
            ];
            for (r, acc) in acc.iter_mut().enumerate() {
                let x = vdupq_n_f32(*ap.add(r * k + p));
                for j in 0..4 {
                    acc[j] = vfmaq_f32(acc[j], b[j], x);
                }
            }
        }
        // the column scales once, at the end
        for (o, acc) in out.iter_mut().zip(&acc) {
            for (j, v) in acc.iter().enumerate() {
                vst1q_f32(o.as_mut_ptr().add(4 * j), vfmaq_f32(start[j], *v, s[j]));
            }
        }
    }
}

impl QuantF {
    /// Panels jp0..jp1 of m (<= 8) rows into o (m x (jp1 - jp0) * NR), weights widened in registers.
    #[inline(always)]
    fn panels_small(&self, a: &[f32], m: usize, bias: Option<&[f32]>, jp0: usize, jp1: usize, o: &mut [f32]) {
        let (n, k) = (self.n, self.k);
        let w = (jp1 - jp0) * NR;
        // few rows on x86-64: several panels at a time (four for one or two rows, two for three or four on AVX-512)
        #[cfg(target_arch = "x86_64")]
        let start = {
            let mut jp = jp0;
            let lvl = x86();
            let pp = if m <= 2 && lvl >= X86::Avx { 4 } else if m <= 4 && lvl >= X86::Avx512 { 2 } else { 0 };
            if pp > 0 {
                let zero = [0f32; 4 * NR];
                while jp + pp <= jp1 && (jp + pp) * NR <= n {
                    let init = bias.map_or(&zero[..], |b| &b[jp * NR..(jp + pp) * NR]);
                    let c0 = (jp - jp0) * NR;
                    assert!(a.len() >= m * k && c0 + pp * NR + (m - 1) * w <= o.len() && self.q.len() >= (jp + pp) * k * NR && self.s.len() >= (jp + pp) * NR);
                    #[allow(unsafe_code)]
                    // SAFETY: panels jp..jp + pp of q (k x NR each), their pp x NR scales and init values, m rows of k
                    // in a, pp x NR columns of m rows of o (row stride w) from c0 (asserted); the level was detected on
                    // this CPU.
                    unsafe {
                        let (q, sc, op) = (self.q.as_ptr().add(jp * k * NR), self.s.as_ptr().add(jp * NR), o.as_mut_ptr().add(c0));
                        match (lvl, m) {
                            (X86::Avx512, 4) => x86::q8p_avx512::<4, 2>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (X86::Avx512, 3) => x86::q8p_avx512::<3, 2>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (X86::Avx512, 2) => x86::q8p_avx512::<2, 4>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (X86::Avx512, _) => x86::q8p_avx512::<1, 4>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (X86::Avx2, 2) => x86::q8p_avx2::<2>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (X86::Avx2, _) => x86::q8p_avx2::<1>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            (_, 2) => x86::q8p_avx::<2>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                            _ => x86::q8p_avx::<1>(a.as_ptr(), k, q, sc, init.as_ptr(), op, w),
                        }
                    }
                    jp += pp;
                }
            }
            jp
        };
        #[cfg(not(target_arch = "x86_64"))]
        let start = jp0;
        for jp in start..jp1 {
            let j0 = jp * NR;
            let cols = NR.min(n - j0);
            let mut init = [0f32; NR];
            if let Some(b) = bias {
                init[..cols].copy_from_slice(&b[j0..j0 + cols]);
            }
            let panel = &self.q[jp * k * NR..(jp + 1) * k * NR];
            let sc: &[f32; NR] = self.s[j0..j0 + NR].try_into().unwrap();
            let mut i = 0;
            while i < m {
                let rows = 4.min(m - i);
                let mut tile = [[0f32; NR]; 4];
                let a = &a[i * k..(i + rows) * k];
                match rows {
                    4 => kernel_q8::<4>(a, k, panel, sc, &init, &mut tile),
                    3 => kernel_q8::<3>(a, k, panel, sc, &init, (&mut tile[..3]).try_into().unwrap()),
                    2 => kernel_q8::<2>(a, k, panel, sc, &init, (&mut tile[..2]).try_into().unwrap()),
                    _ => kernel_q8::<1>(a, k, panel, sc, &init, (&mut tile[..1]).try_into().unwrap()),
                }
                for r in 0..rows {
                    let o0 = (i + r) * w + (jp - jp0) * NR;
                    o[o0..o0 + NR].copy_from_slice(&tile[r]);
                }
                i += rows;
            }
        }
    }
}

impl Panels for QuantF {
    fn n(&self) -> usize {
        self.n
    }
    fn k(&self) -> usize {
        self.k
    }
    fn panel<'s>(&'s self, jp: usize, scratch: &'s mut [f32]) -> &'s [f32] {
        let k = self.k;
        let q = &self.q[jp * k * NR..(jp + 1) * k * NR];
        let s = &self.s[jp * NR..(jp + 1) * NR];
        for (o, q) in scratch[..k * NR].chunks_exact_mut(NR).zip(q.chunks_exact(NR)) {
            for l in 0..NR {
                o[l] = q[l] as f32 * s[l];
            }
        }
        scratch
    }
}

/// One group (at most 64 k) of a panel of weights that are activations: `cols` outputs' values `x` as int8, in the order of
/// `place`, and their scales.
fn attn_group<'a>(lay: Lay, cols: usize, x: impl Fn(usize) -> &'a [f32], w: &mut [u8], s: &mut [f32]) {
    let mut q = [[0i8; 64]; 8];
    for o in 0..cols {
        let x = x(o);
        let max = absmax(x);
        let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
        s[o] = max / 127.0;
        for (x, q) in x.chunks_exact(8).zip(q[o].chunks_exact_mut(8)) {
            quant8(x, inv, q);
        }
    }
    // U codes of every output in turn
    fn weave<const U: usize>(q: &[[i8; 64]; 8], w: &mut [u8]) {
        for (i, w) in w.chunks_exact_mut(8 * U).enumerate() {
            for (w, q) in w.chunks_exact_mut(U).zip(q) {
                let (w, q): (&mut [u8; U], &[i8; U]) = (w.try_into().unwrap(), q[i * U..(i + 1) * U].try_into().unwrap());
                *w = q.map(|q| q as u8);
            }
        }
    }
    if lay == Lay::Dot4 { weave::<4>(&q, w) } else { weave::<8>(&q, w) }
}

/// Dynamic INT8 attention Q * K^T (rows x dh) * (tk x dh)^T -> (rows x tk) on integer paths (aarch64 dotprod/i8mm),
/// falling back to f32 `Packed` GEMM elsewhere.
pub fn gemm_attn_qk(q: &[f32], rows: usize, k: &[f32], tk: usize, dh: usize, k_stride: usize, col0: usize) -> Vec<f32> {
    let p = path();
    let use_int8 = matches!(p, Path::Dot | Path::Mmla)
        || (cfg!(all(target_arch = "wasm32", target_feature = "simd128", not(target_feature = "relaxed-simd"))) && p == Path::Wasm);
    if use_int8 && dh >= 16 && dh % 16 == 0 && rows >= 128 && tk >= 128 {
        let group = if dh % 64 == 0 { 64 } else if dh % 32 == 0 { 32 } else { 16 };
        let ng = dh / group;
        let lay = if p == Path::Dot { Lay::Dot4 } else { Lay::Pair };
        let wd = lay.width();
        let pb = dh * wd;
        let np = tk.div_ceil(wd);
        let mut w = vec![0u8; np * pb];
        let mut s = crate::pool::zeros(np * ng * wd);
        for jp in 0..np {
            let cols = wd.min(tk - jp * wd);
            for c in 0..ng {
                let at = jp * ng + c;
                let x = |o: usize| &k[(jp * wd + o) * k_stride + col0 + c * group..][..group];
                attn_group(lay, cols, x, &mut w[at * group * wd..][..group * wd], &mut s[at * wd..][..wd]);
            }
        }
        let qk = Quant {
            n: tk,
            k: dh,
            group,
            int4: false,
            lay,
            w,
            #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
            file: None,
            s,
        };
        let out = qk.gemm(q, rows, None);
        crate::pool::give(qk.s);
        return out;
    }
    let kp = Packed::from_strided_rows(k, tk, dh, k_stride, col0);
    gemm(q, rows, &kp, None)
}

/// Dynamic INT8 attention W * V (rows x tk) * (tk x dh) -> (rows x dh) on integer paths (aarch64 dotprod/i8mm),
/// falling back to f32 `Packed` GEMM elsewhere.
pub fn gemm_attn_wv(att: &[f32], rows: usize, tk: usize, v: &[f32], dh: usize, v_stride: usize, col0: usize) -> Vec<f32> {
    let p = path();
    let use_int8 = matches!(p, Path::Dot | Path::Mmla)
        || (cfg!(all(target_arch = "wasm32", target_feature = "simd128", not(target_feature = "relaxed-simd"))) && p == Path::Wasm);
    if use_int8 && rows >= 128 && tk >= 128 {
        const G: usize = 64;
        let k_pad = tk.next_multiple_of(G);
        let ng = k_pad / G;
        let lay = if p == Path::Dot { Lay::Dot4 } else { Lay::Pair };
        let wd = lay.width();
        let pb = k_pad * wd;
        let np = dh.div_ceil(wd);
        let mut w = vec![0u8; np * pb];
        let mut s = crate::pool::zeros(np * ng * wd);
        // Process 8 output columns (1 full panel) per group of 64 time steps to read V with sequential 8-float loads.
        let mut tile = [[0f32; G]; 8];
        for jp in 0..np {
            let j0 = jp * wd;
            let cols = wd.min(dh - j0);
            for c in 0..ng {
                let t0 = c * G;
                let t1 = (t0 + G).min(tk);
                let len = t1 - t0;
                for l in 0..len {
                    let row = &v[(t0 + l) * v_stride + col0 + j0..];
                    for o in 0..cols {
                        tile[o][l] = row[o];
                    }
                }
                if len < G {
                    for o in 0..cols {
                        tile[o][len..G].fill(0.0);
                    }
                }
                let at = jp * ng + c;
                attn_group(lay, cols, |o| &tile[o], &mut w[at * G * wd..][..G * wd], &mut s[at * wd..][..wd]);
            }
        }
        let vm = Quant {
            n: dh,
            k: k_pad,
            group: G,
            int4: false,
            lay,
            w,
            #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
            file: None,
            s,
        };
        let out = if k_pad == tk {
            vm.gemm(att, rows, None)
        } else {
            let mut att_pad = crate::pool::zeros(rows * k_pad);
            for r in 0..rows {
                att_pad[r * k_pad..r * k_pad + tk].copy_from_slice(&att[r * tk..(r + 1) * tk]);
            }
            let o = vm.gemm(&att_pad, rows, None);
            crate::pool::give(att_pad);
            o
        };
        crate::pool::give(vm.s);
        return out;
    }
    let vp = Packed::from_strided_cols(v, tk, dh, v_stride, col0);
    gemm(att, rows, &vp, None)
}

pub enum Weight {
    F32(Packed),
    Int(Quant),
    I8(QuantF),
}

/// y = x W^T + b, with W in PyTorch Linear layout (n x k).
pub struct Linear {
    pub w: Weight,
    pub b: Option<Vec<f32>>,
}

impl Linear {
    pub fn n(&self) -> usize {
        match &self.w {
            Weight::F32(p) => p.n,
            Weight::Int(q) => q.n,
            Weight::I8(q) => q.n,
        }
    }

    /// x: m rows of k.
    pub fn apply(&self, x: &[f32], m: usize) -> Vec<f32> {
        match &self.w {
            Weight::F32(p) => gemm(x, m, p, self.b.as_deref()),
            Weight::Int(q) => q.gemm(x, m, self.b.as_deref()),
            Weight::I8(q) => q.gemm(x, m, self.b.as_deref()),
        }
    }
}

// ---------------------------------------------------------------------------------------------- x86-64

/// SIMD level of an x86-64 CPU, detected at run time: SSE2 (every x86-64; what the plain Rust auto-vectorizes to),
/// SSSE3 (Core 2 on, and the Celerons and Pentiums without AVX: only the integer kernel differs from SSE2),
/// AVX without AVX2 (Sandy Bridge, Ivy Bridge, Bulldozer), AVX2 with FMA (Haswell, Zen 1 on), AVX-512 F/BW/DQ/VL
/// (Skylake-X, Ice Lake, Zen 4 on). Every level computes the same products and sums in the same order: the same bits.
/// std builds: TINYASR_X86=sse2|ssse3|avx|avx2 caps it (for tests).
#[cfg(target_arch = "x86_64")]
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub enum X86 {
    Sse2,
    Ssse3,
    Avx,
    Avx2,
    Avx512,
}

#[cfg(target_arch = "x86_64")]
pub fn x86() -> X86 {
    use core::sync::atomic::{AtomicU8, Ordering};
    // 0 not known yet, else X86 as u8 + 1
    static L: AtomicU8 = AtomicU8::new(0);
    let v = L.load(Ordering::Relaxed);
    if v != 0 {
        return [X86::Sse2, X86::Ssse3, X86::Avx, X86::Avx2, X86::Avx512][v as usize - 1];
    }
    #[cfg(feature = "std")]
    let l = {
        use std::arch::is_x86_feature_detected as has;
        let avx2 = has!("avx2") && has!("fma");
        let avx512 = avx2 && has!("avx512f") && has!("avx512bw") && has!("avx512dq") && has!("avx512vl");
        let l = if avx512 { X86::Avx512 } else if avx2 { X86::Avx2 } else if has!("avx") { X86::Avx } else if has!("ssse3") { X86::Ssse3 } else { X86::Sse2 };
        match std::env::var("TINYASR_X86").as_deref() {
            Ok("sse2") => X86::Sse2,
            Ok("ssse3") => l.min(X86::Ssse3),
            Ok("avx") => l.min(X86::Avx),
            Ok("avx2") => l.min(X86::Avx2),
            _ => l,
        }
    };
    #[cfg(not(feature = "std"))]
    let l = if cfg!(all(target_feature = "avx512f", target_feature = "avx512bw", target_feature = "avx512dq", target_feature = "avx512vl")) {
        X86::Avx512
    } else if cfg!(all(target_feature = "avx2", target_feature = "fma")) {
        X86::Avx2
    } else if cfg!(target_feature = "avx") {
        X86::Avx
    } else if cfg!(target_feature = "ssse3") {
        X86::Ssse3
    } else {
        X86::Sse2
    };
    L.store(l as u8 + 1, Ordering::Relaxed);
    l
}

// integer weights x int8 activations: its own file
#[cfg(target_arch = "x86_64")]
#[path = "x86_int.rs"]
#[allow(unsafe_code, clippy::needless_range_loop)]
mod x86_int;
#[cfg(target_arch = "x86_64")]
use x86_int::int_x86;

// activations
#[cfg(target_arch = "x86_64")]
#[path = "x86_math.rs"]
#[allow(unsafe_code)]
pub mod x86_math;

#[cfg(target_arch = "x86_64")]
#[allow(unsafe_code, clippy::needless_range_loop)]
mod x86 {
    use super::NR;
    use core::arch::x86_64::*;

    /// `kernel` on AVX: R rows x 16 columns in 2R ymm accumulators; product, then sum (not fused): the same bits.
    #[inline(always)]
    unsafe fn kernel_avx<const R: usize>(a: *const f32, k: usize, panel: *const f32, init: &[f32; NR], out: &mut [[f32; NR]]) {
        // SAFETY: the caller's a holds R rows of k, panel k x 16, out R rows.
        unsafe {
            let start = [_mm256_loadu_ps(init.as_ptr()), _mm256_loadu_ps(init.as_ptr().add(8))];
            let mut acc = [start; R];
            for p in 0..k {
                let b = panel.add(p * NR);
                let (b0, b1) = (_mm256_loadu_ps(b), _mm256_loadu_ps(b.add(8)));
                for r in 0..R {
                    let x = _mm256_broadcast_ss(&*a.add(r * k + p));
                    acc[r][0] = _mm256_add_ps(acc[r][0], _mm256_mul_ps(x, b0));
                    acc[r][1] = _mm256_add_ps(acc[r][1], _mm256_mul_ps(x, b1));
                }
            }
            for r in 0..R {
                _mm256_storeu_ps(out[r].as_mut_ptr(), acc[r][0]);
                _mm256_storeu_ps(out[r].as_mut_ptr().add(8), acc[r][1]);
            }
        }
    }

    /// `kernel` on AVX-512: R rows x 16 columns, one zmm accumulator per row.
    #[inline(always)]
    unsafe fn kernel_avx512<const R: usize>(a: *const f32, k: usize, panel: *const f32, init: &[f32; NR], out: &mut [[f32; NR]]) {
        // SAFETY: as `kernel_avx`.
        unsafe {
            let mut acc = [_mm512_loadu_ps(init.as_ptr()); R];
            for p in 0..k {
                let b = _mm512_loadu_ps(panel.add(p * NR));
                for r in 0..R {
                    acc[r] = _mm512_add_ps(acc[r], _mm512_mul_ps(_mm512_set1_ps(*a.add(r * k + p)), b));
                }
            }
            for r in 0..R {
                _mm512_storeu_ps(out[r].as_mut_ptr(), acc[r]);
            }
        }
    }

    /// `super::rows` with MR rows per call (fewer for the last ones).
    macro_rules! rows {
        ($name:ident, $feat:literal, $kernel:ident, $mr:literal, $($r:literal)*) => {
            #[target_feature(enable = $feat)]
            pub unsafe fn $name(a: &[f32], k: usize, panel: &[f32], init: &[f32; NR], out: &mut [f32], stride: usize, cols: usize) {
                let m = a.len() / k;
                assert!(panel.len() >= k * NR && cols <= NR && (m == 0 || out.len() >= (m - 1) * stride + cols));
                let mut tile = [[0f32; NR]; $mr];
                let mut i = 0;
                while i < m {
                    let rows = (m - i).min($mr);
                    // SAFETY: rows i..i + rows of a, the whole panel (asserted).
                    unsafe {
                        match rows {
                            $($r => $kernel::<$r>(a.as_ptr().add(i * k), k, panel.as_ptr(), init, &mut tile),)*
                            _ => unreachable!(),
                        }
                    }
                    for r in 0..rows {
                        out[(i + r) * stride..(i + r) * stride + cols].copy_from_slice(&tile[r][..cols]);
                    }
                    i += rows;
                }
            }
        };
    }
    rows!(rows_avx, "avx", kernel_avx, 6, 1 2 3 4 5 6);
    rows!(rows_avx512, "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma", kernel_avx512, 12, 1 2 3 4 5 6 7 8 9 10 11 12);

    /// One 64-byte block of an integer panel (8 outputs x 8 bytes, in pairs [output 2p | output 2p + 1]) transposed:
    /// vector j holds byte 2j of outputs 0..8 (low half), byte 2j + 1 (high half).
    #[inline(always)]
    unsafe fn transpose(wp: *const u8) -> [__m128i; 4] {
        // SAFETY: the caller's wp points to 64 bytes; SSSE3 is part of every level that calls this.
        unsafe {
            let wp = wp as *const __m128i;
            // 16-bit lanes (output 2p, 2p + 1) of byte i
            let il = _mm_setr_epi8(0, 8, 1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15);
            let q: [__m128i; 4] = core::array::from_fn(|p| _mm_shuffle_epi8(_mm_loadu_si128(wp.add(p)), il));
            // 32-bit lanes: outputs 0..4 (resp. 4..8) of bytes 0..4 and 4..8
            let (l01, h01) = (_mm_unpacklo_epi16(q[0], q[1]), _mm_unpackhi_epi16(q[0], q[1]));
            let (l23, h23) = (_mm_unpacklo_epi16(q[2], q[3]), _mm_unpackhi_epi16(q[2], q[3]));
            [_mm_unpacklo_epi32(l01, l23), _mm_unpackhi_epi32(l01, l23), _mm_unpacklo_epi32(h01, h23), _mm_unpackhi_epi32(h01, h23)]
        }
    }

    /// `Quant` times R rows with the weights widened in registers (no f32 panel), AVX2: 8 outputs (one integer panel,
    /// ymm). Per output the sum of the panel path (init, then + x * w in k order, product then sum): the same bits.
    #[inline(always)]
    #[allow(clippy::too_many_arguments)]
    unsafe fn quant8_avx2<const R: usize, const INT4: bool>(a: *const f32, k: usize, w: *const u8, s: *const f32, g: usize, init: *const f32, out: *mut f32, stride: usize) {
        let ks = if INT4 { 16 } else { 8 };
        // SAFETY: the caller's a holds R rows of k, w one panel, s its scales, out R rows of 8 at `stride`.
        unsafe {
            let mask = _mm_set1_epi8(0xf0u8 as i8);
            let mut acc = [_mm256_loadu_ps(init); R];
            for b in 0..k / ks {
                let k0 = b * ks;
                let sc = _mm256_loadu_ps(s.add(k0 / g * 8));
                let t = transpose(w.add(b * 64));
                let byte = |i: usize| if i % 2 == 0 { t[i / 2] } else { _mm_unpackhi_epi64(t[i / 2], t[i / 2]) };
                let wv = |v: __m128i| _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_cvtepi8_epi32(v)), sc);
                for h in 0..if INT4 { 2 } else { 1 } {
                    for i in 0..8 {
                        let v = byte(i);
                        let wf = wv(if !INT4 { v } else if h == 0 { _mm_and_si128(_mm_slli_epi16::<4>(v), mask) } else { _mm_and_si128(v, mask) });
                        let kk = k0 + 8 * h + i;
                        for r in 0..R {
                            acc[r] = _mm256_add_ps(acc[r], _mm256_mul_ps(_mm256_broadcast_ss(&*a.add(r * k + kk)), wf));
                        }
                    }
                }
            }
            for r in 0..R {
                _mm256_storeu_ps(out.add(r * stride), acc[r]);
            }
        }
    }

    /// As `quant8_avx2` on AVX-512: 16 outputs (two integer panels w0, w1 with scales s0, s1; zmm).
    #[inline(always)]
    #[allow(clippy::too_many_arguments)]
    unsafe fn quant16_avx512<const R: usize, const INT4: bool>(a: *const f32, k: usize, w0: *const u8, w1: *const u8, s0: *const f32, s1: *const f32, g: usize, init: *const f32, out: *mut f32, stride: usize) {
        let ks = if INT4 { 16 } else { 8 };
        // SAFETY: as `quant8_avx2`, for two panels and 16 outputs.
        unsafe {
            let mask = _mm_set1_epi8(0xf0u8 as i8);
            let mut acc = [_mm512_loadu_ps(init); R];
            for b in 0..k / ks {
                let k0 = b * ks;
                let sc = _mm512_insertf32x8::<1>(_mm512_castps256_ps512(_mm256_loadu_ps(s0.add(k0 / g * 8))), _mm256_loadu_ps(s1.add(k0 / g * 8)));
                let (t0, t1) = (transpose(w0.add(b * 64)), transpose(w1.add(b * 64)));
                // byte i of outputs 0..8 (low half), 8..16 (high half)
                let byte = |i: usize| if i % 2 == 0 { _mm_unpacklo_epi64(t0[i / 2], t1[i / 2]) } else { _mm_unpackhi_epi64(t0[i / 2], t1[i / 2]) };
                let wv = |v: __m128i| _mm512_mul_ps(_mm512_cvtepi32_ps(_mm512_cvtepi8_epi32(v)), sc);
                for h in 0..if INT4 { 2 } else { 1 } {
                    for i in 0..8 {
                        let v = byte(i);
                        let wf = wv(if !INT4 { v } else if h == 0 { _mm_and_si128(_mm_slli_epi16::<4>(v), mask) } else { _mm_and_si128(v, mask) });
                        let kk = k0 + 8 * h + i;
                        for r in 0..R {
                            acc[r] = _mm512_add_ps(acc[r], _mm512_mul_ps(_mm512_set1_ps(*a.add(r * k + kk)), wf));
                        }
                    }
                }
            }
            for r in 0..R {
                _mm512_storeu_ps(out.add(r * stride), acc[r]);
            }
        }
    }

    /// `Quant` panels jp0..jp1 (of 8 outputs) times m rows into o (row r at r * stride, panel jp at (jp - jp0) * 8;
    /// whole panels: o is wide enough), bias in `init` (8 per panel), weights widened in registers.
    #[target_feature(enable = "avx2,fma")]
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn quant_avx2(q: &super::Quant, a: &[f32], m: usize, init: &[f32], jp0: usize, jp1: usize, o: &mut [f32], stride: usize) {
        let (k, g, ng, pb) = (q.k, q.group, q.k / q.group, q.panel_bytes());
        assert!(a.len() >= m * k && init.len() >= jp1 * 8 && q.w.len() >= jp1 * pb && q.s.len() >= jp1 * ng * 8 && (m == 0 || o.len() >= (m - 1) * stride + (jp1 - jp0) * 8));
        for jp in jp0..jp1 {
            let mut i = 0;
            while i < m {
                let rows = (m - i).min(8);
                // SAFETY: rows i..i + rows, panel jp, its 8 outputs of o (asserted).
                unsafe {
                    let (ap, w, s, ip, op) = (a.as_ptr().add(i * k), q.w.as_ptr().add(jp * pb), q.s.as_ptr().add(jp * ng * 8), init.as_ptr().add(jp * 8), o.as_mut_ptr().add(i * stride + (jp - jp0) * 8));
                    macro_rules! go {
                        ($($r:literal)*) => {
                            match (rows, q.int4) {
                                $(($r, true) => quant8_avx2::<$r, true>(ap, k, w, s, g, ip, op, stride),
                                ($r, false) => quant8_avx2::<$r, false>(ap, k, w, s, g, ip, op, stride),)*
                                _ => unreachable!(),
                            }
                        };
                    }
                    go!(1 2 3 4 5 6 7 8);
                }
                i += rows;
            }
        }
    }

    /// `quant_avx2` on AVX-512, two panels at a time (jp0 even; a last odd panel pairs with zero scales, so its
    /// missing outputs are zeros: o must be wide enough for whole pairs).
    #[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma")]
    #[allow(clippy::too_many_arguments)]
    pub unsafe fn quant_avx512(q: &super::Quant, a: &[f32], m: usize, init: &[f32], jp0: usize, jp1: usize, o: &mut [f32], stride: usize) {
        let (k, g, ng, pb) = (q.k, q.group, q.k / q.group, q.panel_bytes());
        let np = q.n.div_ceil(8);
        let pairs = (jp1 - jp0).div_ceil(2);
        assert!(jp0 % 2 == 0 && jp1 <= np && a.len() >= m * k && init.len() >= jp0 * 8 + pairs * 16 && q.w.len() >= jp1 * pb && q.s.len() >= jp1 * ng * 8);
        assert!(m == 0 || o.len() >= (m - 1) * stride + pairs * 16);
        let zero = vec![0f32; ng * 8];
        for pp in 0..pairs {
            let (j0, j1) = (jp0 + 2 * pp, jp0 + 2 * pp + 1);
            let mut i = 0;
            while i < m {
                let rows = (m - i).min(8);
                // SAFETY: rows i..i + rows, panels j0 and j1 (or j0 again, with zero scales), their 16 outputs of o.
                unsafe {
                    let ap = a.as_ptr().add(i * k);
                    let (w0, s0) = (q.w.as_ptr().add(j0 * pb), q.s.as_ptr().add(j0 * ng * 8));
                    let (w1, s1) = if j1 < jp1 { (q.w.as_ptr().add(j1 * pb), q.s.as_ptr().add(j1 * ng * 8)) } else { (w0, zero.as_ptr()) };
                    let (ip, op) = (init.as_ptr().add(j0 * 8), o.as_mut_ptr().add(i * stride + 2 * pp * 8));
                    macro_rules! go {
                        ($($r:literal)*) => {
                            match (rows, q.int4) {
                                $(($r, true) => quant16_avx512::<$r, true>(ap, k, w0, w1, s0, s1, g, ip, op, stride),
                                ($r, false) => quant16_avx512::<$r, false>(ap, k, w0, w1, s0, s1, g, ip, op, stride),)*
                                _ => unreachable!(),
                            }
                        };
                    }
                    go!(1 2 3 4 5 6 7 8);
                }
                i += rows;
            }
        }
    }

    /// `kernel_q8` (non-aarch64) for R rows x P consecutive panels (q: P x k x NR codes, sc, init: P x NR) on
    /// AVX-512, the PR sums independent; per output the same operations in the same order: the same bits.
    #[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma")]
    pub unsafe fn q8p_avx512<const R: usize, const P: usize>(a: *const f32, k: usize, q: *const i8, sc: *const f32, init: *const f32, o: *mut f32, stride: usize) {
        // SAFETY: the caller's bounds (see the call).
        unsafe {
            let mut acc = [[_mm512_setzero_ps(); P]; R];
            for p in 0..k {
                let b: [__m512; P] = core::array::from_fn(|j| _mm512_cvtepi32_ps(_mm512_cvtepi8_epi32(_mm_loadu_si128(q.add((j * k + p) * NR) as *const _))));
                for r in 0..R {
                    let x = _mm512_set1_ps(*a.add(r * k + p));
                    for j in 0..P {
                        acc[r][j] = _mm512_add_ps(acc[r][j], _mm512_mul_ps(x, b[j]));
                    }
                }
            }
            for r in 0..R {
                for j in 0..P {
                    let v = _mm512_add_ps(_mm512_loadu_ps(init.add(j * NR)), _mm512_mul_ps(acc[r][j], _mm512_loadu_ps(sc.add(j * NR))));
                    _mm512_storeu_ps(o.add(r * stride + j * NR), v);
                }
            }
        }
    }

    /// `q8p256` on AVX2.
    #[target_feature(enable = "avx2,fma")]
    pub unsafe fn q8p_avx2<const R: usize>(a: *const f32, k: usize, q: *const i8, sc: *const f32, init: *const f32, o: *mut f32, stride: usize) {
        // SAFETY: the caller's bounds; AVX2 enabled here.
        unsafe { q8p256::<R, true>(a, k, q, sc, init, o, stride) }
    }

    /// `q8p256` on AVX without AVX2.
    #[target_feature(enable = "avx")]
    pub unsafe fn q8p_avx<const R: usize>(a: *const f32, k: usize, q: *const i8, sc: *const f32, init: *const f32, o: *mut f32, stride: usize) {
        // SAFETY: the caller's bounds.
        unsafe { q8p256::<R, false>(a, k, q, sc, init, o, stride) }
    }

    /// `q8p_avx512` (P = 4) on ymm: every NR = 16 columns as two halves of 8, the codes widened by AVX2 or in two
    /// SSE4.1 halves.
    #[inline(always)]
    unsafe fn q8p256<const R: usize, const AVX2: bool>(a: *const f32, k: usize, q: *const i8, sc: *const f32, init: *const f32, o: *mut f32, stride: usize) {
        // SAFETY: the caller's bounds (see the call); AVX2 intrinsics only when the caller enables AVX2.
        unsafe {
            let widen = |p: *const i8| {
                let v = _mm_loadl_epi64(p as *const _);
                let i = if AVX2 { _mm256_cvtepi8_epi32(v) } else { _mm256_set_m128i(_mm_cvtepi8_epi32(_mm_srli_si128::<4>(v)), _mm_cvtepi8_epi32(v)) };
                _mm256_cvtepi32_ps(i)
            };
            let mut acc = [[_mm256_setzero_ps(); 8]; R];
            for p in 0..k {
                let b: [__m256; 8] = core::array::from_fn(|h| widen(q.add(((h / 2) * k + p) * NR + 8 * (h % 2))));
                for r in 0..R {
                    let x = _mm256_set1_ps(*a.add(r * k + p));
                    for h in 0..8 {
                        acc[r][h] = _mm256_add_ps(acc[r][h], _mm256_mul_ps(x, b[h]));
                    }
                }
            }
            for r in 0..R {
                for h in 0..8 {
                    let v = _mm256_add_ps(_mm256_loadu_ps(init.add(8 * h)), _mm256_mul_ps(acc[r][h], _mm256_loadu_ps(sc.add(8 * h))));
                    _mm256_storeu_ps(o.add(r * stride + 8 * h), v);
                }
            }
        }
    }

    /// `super::widen8` on AVX2: every 64-byte block (8 outputs x 8 bytes, in pairs) transposed in registers to 8
    /// vectors of one byte of each output, widened to f32 and scaled (the same product: the same bits).
    #[target_feature(enable = "avx2,fma")]
    pub unsafe fn widen8(int4: bool, w: &[u8], s: &[f32], k: usize, g: usize, out: &mut [f32], c0: usize) {
        let ks = if int4 { 16 } else { 8 };
        assert!(w.len() >= k / ks * 64 && s.len() >= k / g * 8 && out.len() >= k * NR && c0 + 8 <= NR);
        // SAFETY: block b reads w[64b..64b + 64] and the 8 scales of its group, writes rows k0..k0 + ks of out (asserted).
        unsafe {
            let mask = _mm_set1_epi8(0xf0u8 as i8);
            let op = out.as_mut_ptr().add(c0);
            for b in 0..k / ks {
                let k0 = b * ks;
                let sc = _mm256_loadu_ps(s.as_ptr().add(k0 / g * 8));
                let t = transpose(w.as_ptr().add(b * 64));
                for i in 0..8 {
                    let v = if i % 2 == 0 { t[i / 2] } else { _mm_unpackhi_epi64(t[i / 2], t[i / 2]) };
                    let f = |v: __m128i| _mm256_mul_ps(_mm256_cvtepi32_ps(_mm256_cvtepi8_epi32(v)), sc);
                    if int4 {
                        _mm256_storeu_ps(op.add((k0 + i) * NR), f(_mm_and_si128(_mm_slli_epi16::<4>(v), mask)));
                        _mm256_storeu_ps(op.add((k0 + 8 + i) * NR), f(_mm_and_si128(v, mask)));
                    } else {
                        _mm256_storeu_ps(op.add((k0 + i) * NR), f(v));
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_arch = "x86_64")]
    #[test]
    fn x86_swoosh_same_bits() {
        let plain = |v: f32, shift: f32, c: f32| {
            let y = v - shift;
            y.max(0.0) + ln(1.0 + exp(-y.abs())) - 0.08 * v - c
        };
        // every 97th f32 of both signs up to 256, and the largest ones
        let mut x: Vec<f32> = (0..=256f32.to_bits()).step_by(97).flat_map(|b| [f32::from_bits(b), -f32::from_bits(b)]).collect();
        x.extend([1.0, 4.0, 1e30, -1e30, f32::MAX, f32::MIN, f32::INFINITY, f32::MIN_POSITIVE]);
        for (shift, c) in [(4.0, 0.035), (1.0, 0.313_261_7)] {
            let mut y = x.clone();
            let n = x86_math::swoosh(&mut y, shift, c);
            for (x, y) in x[..n].iter().zip(&y) {
                let p = plain(*x, shift, c);
                assert!(p.to_bits() == y.to_bits() || p.is_nan() && y.is_nan(), "{x}: {p} {y}");
            }
        }
    }

    /// What runs on each kind of chip. Apple: A12 has neither; A13, A14, M1 dotprod; A15, M2 and later i8mm as well.
    #[cfg(target_arch = "aarch64")]
    #[test]
    fn kernel_of_each_chip() {
        assert!(by_features(true, false, false) == Path::Neon);
        assert!(by_features(true, false, true) == Path::Dot);
        assert!(by_features(true, true, true) == Path::Dot);
        assert!(by_features(false, false, false) == Path::Neon);
        assert!(by_features(false, false, true) == Path::Dot);
        assert!(by_features(false, true, true) == Path::Mmla);
        #[cfg(feature = "std")]
        {
            let (mmla, dot) = (std::arch::is_aarch64_feature_detected!("i8mm"), std::arch::is_aarch64_feature_detected!("dotprod"));
            let p = path();
            std::println!("dotprod {dot}, i8mm {mmla}, SME2 for programs {}: kernel {p:?}, on request SME2 {}", sme::usable(), sme::on());
            if std::env::var_os("TINYASR_KERNEL").is_none() && std::env::var_os("INT8_DOT").is_none() {
                assert!(p == by_features(cfg!(target_vendor = "apple"), mmla, dot));
            }
        }
    }

    fn rnd(seed: &mut u64) -> f32 {
        *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((*seed >> 33) as f32 / (1u64 << 31) as f32) * 2.0 - 1.0
    }

    /// Every integer kernel this CPU has agrees with the f32 product of the dequantized weights (within int8
    /// activation rounding) and with the portable one (to float rounding).
    #[test]
    fn quant_kernels() {
        let mut seed = 1;
        for &(m, n, k, g, int4) in &[(1, 8, 64, 64, true), (5, 19, 128, 64, true), (33, 40, 512, 64, true), (3, 13, 512, 512, false), (36, 24, 96, 32, false), (2, 7, 32, 16, true)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * if int4 { 8.0 } else { 127.0 }).floor().clamp(if int4 { -8.0 } else { -127.0 }, if int4 { 7.0 } else { 127.0 }) as i8).collect();
            let scales: Vec<f32> = (0..n * k / g).map(|_| 0.01 + rnd(&mut seed).abs() * 0.05).collect();
            let q = Quant::with_layout(n, k, g, int4, Lay::Pair, |j, p| codes[j * k + p], |j, c| scales[j * (k / g) + c]);
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let dense: Vec<f32> = (0..n * k).map(|i| codes[i] as f32 * scales[(i / k) * (k / g) + (i % k) / g]).collect();
            let want_f32 = gemm(&a, m, &Packed::from_rows(&dense, n, k), Some(&bias));
            // the exact product with the activations quantized as the kernels do
            let mut want = vec![0f32; m * n];
            for r in 0..m {
                for j in 0..n {
                    let mut f = bias[j] as f64;
                    for c in 0..k / g {
                        let x = &a[r * k + c * g..r * k + (c + 1) * g];
                        let max = x.iter().fold(0f32, |m, v| m.max(v.abs()));
                        let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
                        let d: i64 = (0..g).map(|p| (x[p] * inv).round() as i64 * codes[j * k + c * g + p] as i64).sum();
                        f += d as f64 * (max / 127.0) as f64 * scales[j * (k / g) + c] as f64;
                    }
                    want[r * n + j] = f as f32;
                    // and that is close to the f32 product
                    assert!((want[r * n + j] - want_f32[r * n + j]).abs() < 0.05 * (k as f32).sqrt() * if int4 { 0.1 } else { 1.0 });
                }
            }
            #[allow(unused_mut)] // only ARMv7 has more; aarch64: `arm_kernels_same_bits`
            let mut paths = vec![Path::Scalar];
            #[cfg(all(target_arch = "arm", any(target_os = "android", target_os = "linux")))]
            paths.push(Path::Neon);
            let mut first: Option<Vec<f32>> = None;
            for &path in &paths {
                let act = pack_act(&a, m, k, g);
                let lanes = &MMLA_LANES;
                let mut got = vec![0f32; m * n];
                let pb = k * if int4 { 4 } else { 8 };
                let ng = k / g;
                for p in 0..m.div_ceil(2) {
                    for jp in 0..n.div_ceil(8) {
                        let mut t = [[[0f32; 4]; 4]; RPMAX];
                        tile(path, 1, int4, &act.q[p * 2 * k..], &act.s[p * ng * 4..], &q.w[jp * pb..], &q.s[jp * ng * 8..], k, g, &mut t);
                        for pp in 0..4 {
                            for (l, &(ri, oi)) in lanes.iter().enumerate() {
                                let (r, o) = (2 * p + ri, jp * 8 + 2 * pp + oi);
                                if r < m && o < n {
                                    got[r * n + o] = t[0][pp][l] + bias[o];
                                }
                            }
                        }
                    }
                }
                // the 2-row-pair kernels, through the driver
                let full = if path == super::path() { Some(q.gemm(&a, m, Some(&bias))) } else { None };
                for i in 0..m * n {
                    let tol = 1e-3 * (1.0 + want[i].abs());
                    assert!((got[i] - want[i]).abs() < tol, "{path:?} m{m} n{n} k{k} g{g} int4 {int4} [{i}]: {} vs {}", got[i], want[i]);
                    if let Some(f) = &full {
                        assert!((f[i] - got[i]).abs() < 1e-4 * (1.0 + got[i].abs()), "{path:?} driver [{i}]");
                    }
                    if let Some(f) = &first {
                        assert!((f[i] - got[i]).abs() < 1e-4 * (1.0 + got[i].abs()), "{path:?} vs scalar [{i}]: {} vs {}", got[i], f[i]);
                    }
                }
                first.get_or_insert(got);
            }
            // the `sdot` layout, through its driver (dotprod CPUs), and its f32 view
            let q4 = Quant::with_layout(n, k, g, int4, Lay::Dot4, |j, p| codes[j * k + p], |j, c| scales[j * (k / g) + c]);
            #[cfg(target_arch = "aarch64")]
            if std::arch::is_aarch64_feature_detected!("dotprod") {
                let got = q4.gemm4(&a, m, Some(&bias), false);
                let f = first.as_ref().unwrap();
                for i in 0..m * n {
                    assert!((got[i] - want[i]).abs() < 1e-3 * (1.0 + want[i].abs()), "sdot m{m} n{n} k{k} [{i}]: {} vs {}", got[i], want[i]);
                    assert!((got[i] - f[i]).abs() < 1e-4 * (1.0 + f[i].abs()), "sdot vs scalar [{i}]");
                }
            }
            let mut scratch4 = vec![0f32; k * NR];
            for jp in 0..n.div_ceil(NR) {
                let pnl = Panels::panel(&q4, jp, &mut scratch4).to_vec();
                for l in 0..NR.min(n - jp * NR) {
                    for p in 0..k {
                        assert_eq!(pnl[p * NR + l], dense[(jp * NR + l) * k + p]);
                    }
                }
            }
            // the f32 view of the packed weights is the dense matrix exactly
            let mut scratch = vec![0f32; k * NR];
            for jp in 0..n.div_ceil(NR) {
                let pnl = Panels::panel(&q, jp, &mut scratch).to_vec();
                for l in 0..NR.min(n - jp * NR) {
                    for p in 0..k {
                        assert_eq!(pnl[p * NR + l], dense[(jp * NR + l) * k + p]);
                    }
                }
            }
        }
    }

    /// The x86-64 integer kernels give the bits of the portable integer product (`tile_scalar`).
    #[cfg(all(target_arch = "x86_64", feature = "std"))]
    #[test]
    fn x86_int_same_bits() {
        use x86_int::IntX86;
        if x86() < X86::Ssse3 {
            return;
        }
        let mut kerns = vec![IntX86::Ssse3];
        if x86() >= X86::Avx {
            kerns.push(IntX86::Avx);
        }
        if x86() >= X86::Avx2 {
            kerns.push(IntX86::Avx2);
            if std::arch::is_x86_feature_detected!("avxvnni") {
                kerns.push(IntX86::AvxVnni);
            }
        }
        if x86() >= X86::Avx512 && std::arch::is_x86_feature_detected!("avx512vnni") {
            kerns.push(IntX86::Avx512Vnni);
        }
        let mut seed = 13;
        for &(m, n, k, g, int4) in &[(1, 8, 64, 64, true), (5, 19, 128, 64, true), (33, 40, 512, 64, true), (3, 13, 512, 512, false), (36, 24, 96, 32, false), (2, 7, 32, 16, true), (17, 70, 1152, 1152, true), (9, 16, 64, 32, false), (1, 32, 512, 512, false), (2, 24, 1024, 64, true), (1, 40, 96, 32, false), (2, 16, 48, 48, true), (3, 9, 160, 80, true), (7, 21, 192, 96, true), (2, 11, 64, 32, false), (4, 88, 512, 512, false), (12, 50, 256, 64, true), (13, 9, 64, 32, true), (25, 17, 128, 128, false), (1, 130, 128, 64, true), (6, 24, 64, 64, true), (4, 100, 192, 64, true)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * if int4 { 8.0 } else { 128.0 }).floor().clamp(if int4 { -8.0 } else { -128.0 }, if int4 { 7.0 } else { 127.0 }) as i8).collect();
            let scales: Vec<f32> = (0..n * k / g).map(|_| 0.01 + rnd(&mut seed).abs() * 0.05).collect();
            // both layouts: the portable product reads one, the x86-64 kernels the other
            let [q, qx] = [Lay::Pair, Lay::Dot4].map(|lay| Quant::with_layout(n, k, g, int4, lay, |j, p| codes[j * k + p], |j, c| scales[j * (k / g) + c]));
            let a: Vec<f32> = (0..m * k).map(|i| if i % 97 == 3 { 0.0 } else { rnd(&mut seed) * 3.0 }).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            // the portable product, kernel call by kernel call
            let act = pack_act(&a, m, k, g);
            let (pb, ng) = (q.panel_bytes(), k / g);
            let mut want = vec![0f32; m * n];
            for p in 0..m.div_ceil(2) {
                for jp in 0..n.div_ceil(8) {
                    let mut t = [[[0f32; 4]; 4]; RPMAX];
                    tile_scalar(1, int4, &act.q[p * 2 * k..], &act.s[p * ng * 4..], &q.w[jp * pb..], &q.s[jp * ng * 8..], k, g, &mut t);
                    for pp in 0..4 {
                        for (l, &(ri, oi)) in MMLA_LANES.iter().enumerate() {
                            let (r, o) = (2 * p + ri, jp * 8 + 2 * pp + oi);
                            if r < m && o < n {
                                want[r * n + o] = t[0][pp][l] + bias[o];
                            }
                        }
                    }
                }
            }
            let np = n.div_ceil(8);
            let mut init = vec![0f32; np * 8];
            init[..n].copy_from_slice(&bias);
            for &kern in &kerns {
                let mut got = vec![0f32; m * n];
                let ax = x86_int::Act::new(kern, int4, &a, m, k, g);
                x86_int::int(kern, &qx, &ax, &init, 0, np, n, &mut got, n);
                for i in 0..m * n {
                    assert_eq!(got[i].to_bits(), want[i].to_bits(), "{kern:?} m{m} n{n} k{k} g{g} int4 {int4} [{i}]: {} vs {}", got[i], want[i]);
                }
            }
        }
    }

    /// x86-64 activation codes are `quant8`'s, ties (half away from zero) and signed zeros included.
    #[cfg(target_arch = "x86_64")]
    #[test]
    #[allow(unsafe_code)]
    fn x86_act_codes() {
        let mut seed = 21;
        // max 127: inv 1, so v * inv is v exactly
        let mut a: Vec<f32> = vec![127.0, -0.0, 0.5, -0.5, 1.5, -1.5, 2.5, -2.5, 126.5, -126.5, 0.49999997, -0.49999997, 3.0, -127.0, 0.0, 64.5];
        a.extend((0..48).map(|_| rnd(&mut seed) * 127.0));
        let ax = x86_int::Act::new(x86_int::IntX86::AvxVnni, true, &a, 1, 64, 16);
        for c in 0..4 {
            let x = &a[c * 16..(c + 1) * 16];
            let max = absmax(x);
            let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
            let mut want = [0i8; 16];
            quant8(&x[..8], inv, &mut want[..8]);
            quant8(&x[8..], inv, &mut want[8..]);
            assert_eq!(&ax.q[c * 16..(c + 1) * 16], &want, "group {c}");
            assert_eq!(ax.off[c], -8 * want.iter().map(|&v| v as i32).sum::<i32>());
        }
        // both x86 routines against `quant8` per group: codes, sums, scales
        for &(m, k, g) in &[(1, 64, 16), (3, 384, 64), (5, 512, 512), (2, 96, 32), (4, 1152, 1152)] {
            let a: Vec<f32> = (0..m * k).map(|i| if i % 37 == 5 { 0.0 } else if i % 41 == 7 { -0.0 } else { rnd(&mut seed) * if i % 3 == 0 { 0.01 } else { 4.0 } }).collect();
            let ng = k / g;
            for lvl in [X86::Avx, X86::Avx512] {
                if x86() < lvl {
                    continue;
                }
                let (mut q, mut s, mut sum) = (vec![0i8; m * k], vec![0f32; m * ng], vec![0i32; m * ng]);
                unsafe {
                    if lvl == X86::Avx512 { x86_int::act_avx512(&a, m, k, g, &mut q, &mut s, &mut sum) } else { x86_int::act_avx(&a, m, k, g, &mut q, &mut s, &mut sum) }
                }
                for i in 0..m * ng {
                    let x = &a[i * g..(i + 1) * g];
                    let max = absmax(x);
                    let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
                    let mut want = vec![0i8; g];
                    for (o, x) in want.chunks_exact_mut(8).zip(x.chunks_exact(8)) {
                        quant8(x, inv, o);
                    }
                    assert_eq!(&q[i * g..(i + 1) * g], &want[..], "{lvl:?} m{m} k{k} g{g} group {i}");
                    assert_eq!(sum[i], want.iter().map(|&v| v as i32).sum::<i32>());
                    assert_eq!(s[i].to_bits(), (max / 127.0).to_bits());
                }
            }
        }
    }

    /// `exp` gives the bits of its plain form (floor, then a float -> int cast) over the whole range.
    #[test]
    #[allow(clippy::approx_constant)] // the polynomial's coefficients, as in `exp`
    fn exp_same_bits() {
        let plain = |x: f32| {
            let t = (x * core::f32::consts::LOG2_E).clamp(-126.0, 126.0);
            let i = t.floor();
            let f = t - i;
            let p = 1.0 + f * (0.693_147_2 + f * (0.240_226_5 + f * (0.055_504_11 + f * (0.009_618_129 + f * 0.001_333_355))));
            f32::from_bits(((i as i32 + 127) as u32) << 23) * p
        };
        let mut seed = 9;
        let special = [0.0, -0.0, 1.0, -1.0, 87.0, -87.0, 88.7, -88.0, 1e30, -1e30, f32::MAX, f32::MIN, f32::MIN_POSITIVE, -f32::MIN_POSITIVE, 1e-40, f32::INFINITY, f32::NEG_INFINITY];
        let xs = special.into_iter().chain((0..2_000_000).map(|i| if i % 2 == 0 { rnd(&mut seed) * 100.0 } else { f32::from_bits((i as u32).wrapping_mul(2_654_435_761)) }));
        for x in xs {
            if x.is_nan() {
                continue;
            }
            assert_eq!(exp(x).to_bits(), plain(x).to_bits(), "{x}");
        }
    }

    /// Every kernel of this CPU gives the bits of the plain definition, for tiles of every size, odd rows and outputs, groups
    /// of 16 to 1024, and the largest sums.
    #[cfg(target_arch = "aarch64")]
    #[test]
    fn arm_kernels_same_bits() {
        let mut seed = 17;
        let shapes = [(8, 16, 16), (17, 64, 32), (40, 128, 64), (23, 96, 96), (31, 512, 512), (16, 1024, 1024)];
        for (m, n, k, g, int4, top) in (1..=20).chain([33, 51, 65]).flat_map(|m| shapes.map(|(n, k, g)| (m, n, k, g))).flat_map(|(m, n, k, g)| [(m, n, k, g, true, m == 20), (m, n, k, g, false, m == 20)]) {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * 128.0) as i8 >> if int4 { 4 } else { 0 }).map(|v| if top { if int4 { -8 } else { -128 } } else { v }).collect();
            let scales: Vec<f32> = (0..n * k / g).map(|_| 0.01 + rnd(&mut seed).abs() * 0.05).collect();
            let a: Vec<f32> = (0..m * k).map(|i| if top { [1.0, -1.0][i / k % 2] } else { rnd(&mut seed) }).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let (q, sa) = pack_rows(&a, m, k, g);
            let quant = |lay| Quant::with_layout(n, k, g, int4, lay, |j, p| codes[j * k + p], |j, c| scales[j * (k / g) + c]);
            let (pair, dot) = (quant(Lay::Pair), quant(Lay::Dot4));
            let mut want = vec![0f32; m * n];
            for (i, want) in want.iter_mut().enumerate() {
                let (r, j) = (i / n, i % n);
                let mut f = 0f32;
                for c in 0..k / g {
                    let d: i32 = (c * g..(c + 1) * g).map(|p| q[r * k + p] as i32 * pair.at(j, p).0 as i32).sum();
                    f = (d as f32).mul_add(pair.at(j, c * g).1 * sa[r * (k / g) + c], f);
                }
                *want = f + bias[j];
            }
            let check = |what: &str, go: &dyn Fn(&mut [f32])| {
                let mut got = vec![0f32; m * n];
                go(&mut got);
                assert!(got == want, "{what} m{m} n{n} k{k} g{g} int4 {int4}");
            };
            let np = n.div_ceil(8);
            check("neon", &|out| pair.block4_neon(&q, &sa, m, 0, np, &bias, out, 0, n));
            if std::arch::is_aarch64_feature_detected!("dotprod") {
                check("sdot", &|out| dot.block4_neon(&q, &sa, m, 0, np, &bias, out, 0, n));
            }
            if has_i8mm() {
                check("i8mm", &|out| pair.block_mm(&pack_act(&a, m, k, g), m, 0, np, &bias, out, 0, n));
            }
        }
    }

    /// Activations as int8 are the plain definition's, by rows and in pairs: any number of groups, groups of zeros, halves.
    #[cfg(target_arch = "aarch64")]
    #[test]
    fn arm_packing_same_bits() {
        let mut seed = 23;
        for (m, groups, g) in [(1, 1, 16), (2, 3, 64), (3, 4, 48), (5, 5, 16), (4, 9, 128), (7, 2, 512)] {
            let k = groups * g;
            let mut a: Vec<f32> = (0..m * k).map(|i| if i % 3 == 0 { (rnd(&mut seed) * 127.0).trunc() + 0.5 } else { rnd(&mut seed) * 126.0 }).collect();
            a.chunks_exact_mut(g).step_by(2).for_each(|x| x[g / 2] = -127.0); // so that the codes are the values, rounded
            a.chunks_exact_mut(g).skip(1).step_by(5).for_each(|x| x.fill(0.0));
            let (q, s) = pack_rows(&a, m, k, g);
            let act = pack_act(&a, m, k, g);
            for (at, x) in a.chunks_exact(g).enumerate() {
                let (r, c) = (at / groups, at % groups);
                let max = x.iter().fold(0f32, |m, v| m.max(v.abs()));
                let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
                let pair = (r / 2 * groups + c) * 4 + r % 2 * 2;
                assert_eq!([s[at], act.s[pair], act.s[pair + 1]], [max / 127.0; 3]);
                for (i, v) in x.iter().enumerate() {
                    let (code, p) = ((v * inv).round() as i8, c * g + i);
                    assert_eq!([q[r * k + p], act.q[r / 2 * 2 * k + p / 8 * 16 + r % 2 * 8 + p % 8]], [code; 2], "{v} of {max}");
                }
            }
        }
    }

    /// The vector functions give the bits of the same steps one value at a time, fused.
    #[cfg(target_arch = "aarch64")]
    #[test]
    #[allow(clippy::approx_constant)]
    fn arm_functions_same_bits() {
        // the taps of a convolution: a product and a sum a tap, each rounded
        let value = |i: usize| ((i * 7919) % 2003) as f32 / 177.0 - 5.0;
        let data: Vec<f32> = (0..64 * 16).map(value).collect();
        for taps in [0, 1, 2, 7] {
            let tap = |t: usize, l: usize| (data[t * 64 + l], data[(t + 8) * 64 + l]);
            let init: Vec<f32> = (0..64).map(|l| value(l + 5)).collect();
            let want: Vec<u32> = (0..64).map(|l| (0..taps).fold(init[l], |a, t| a + tap(t, l).0 * tap(t, l).1).to_bits()).collect();
            let mut out = vec![0f32; 64];
            taps64(&mut out, &init, 0, (0..taps).map(|t| (&data[t * 64..], &data[(t + 8) * 64..])));
            assert_eq!(out.iter().map(|v| v.to_bits()).collect::<Vec<u32>>(), want, "{taps} taps");
        }
        let horner = |x: f32, top: f32, c: &[f32]| c.iter().fold(top, |p, &c| p.mul_add(x, c));
        let exp2 = |t: f32| horner(t - t.floor(), 0.001_333_355, &[0.009_618_129, 0.055_504_11, 0.240_226_5, 0.693_147_2, 1.0]) * 2f32.powi(t.floor() as i32);
        let l = core::f32::consts::LOG2_E;
        let swoosh = |v: f32, a: f32, b: f32, shift: f32, c: f32| {
            let y = v.mul_add(b, -shift);
            let e = exp2((y.abs() * -l).max(-126.0));
            let q = horner(e, -0.006_452_612_6, &[0.036_084_52, -0.095_322_49, 0.167_647_85, -0.240_730_76, 0.331_798_26, -0.499_874_06, 0.999_996_4]);
            (-0.08f32).mul_add(v, a.mul_add(e.mul_add(q, y.max(0.0)), -c))
        };
        let mut seed = 5;
        let x: Vec<f32> = (0..4096).map(|i| [0.0, -0.0, 1e-30, 88.0, -88.0, 300.0, -300.0, 1e30].get(i).copied().unwrap_or_else(|| rnd(&mut seed) * 30.0)).collect();
        let check = |what: &str, go: &dyn Fn(&mut [f32]), want: &dyn Fn(f32) -> f32| {
            for n in [16, 32, 48, 4096] {
                let mut y = x[..n].to_vec();
                go(&mut y);
                for (y, &x) in y.iter().zip(&x) {
                    assert!(y.to_bits() == want(x).to_bits(), "{what}({x}), {n} values: {y} vs {}", want(x));
                }
            }
        };
        check("swoosh", &|x| swoosh4(x, 4.0, 0.035), &|v| swoosh(v, 1.0, 1.0, 4.0, 0.035));
        check("swash", &swash4, &|v| swoosh(v, 0.25, 4.0, 1.0, 0.078_315_42));
        let logistic = |v: f32| 1.0 + exp2((v * -l).clamp(-126.0, 126.0));
        check("sigmoid", &sigmoid_inplace, &|v| 1.0 / logistic(v));
        check("silu", &silu4, &|v| v / logistic(v));
    }

    #[cfg(target_arch = "aarch64")]
    #[test]
    fn swoosh_neon_matches_scalar() {
        let mut seed = 3;
        let x: Vec<f32> = (0..4096).map(|i| if i < 64 { (i as f32 - 32.0) * 3.0 } else { rnd(&mut seed) * 20.0 }).collect();
        for (shift, c) in [(4.0, 0.035), (1.0, 0.313_261_7)] {
            let mut y = x.clone();
            swoosh4(&mut y, shift, c);
            for (a, &v) in y.iter().zip(&x) {
                let sp = (v - shift).max(0.0) + ln(1.0 + exp(-(v - shift).abs()));
                let want = sp - 0.08 * v - c;
                assert!((a - want).abs() <= 4e-7 * (1.0 + want.abs()), "{v}: {a} vs {want}");
            }
        }
    }

    /// Any number of threads gives the same bits (row blocks, column groups, the few-rows paths).
    #[cfg(feature = "std")]
    #[test]
    fn threads_same_bits() {
        use crate::par::{Exec, Pool, enter};
        let ex = std::sync::Arc::new(Exec::Pool(Pool::new(3)));
        let mut seed = 11;
        for &(m, n, k, g, int4) in &[(1, 2080, 512, 512, false), (4, 2048, 512, 512, false), (16, 1536, 512, 64, true), (300, 768, 256, 64, true), (77, 384, 128, 128, false)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * 7.9).floor() as i8).collect();
            let sc: Vec<f32> = (0..n * k / g).map(|_| 0.01 + rnd(&mut seed).abs() * 0.05).collect();
            let q = Quant::with_layout(n, k, g, int4, if path() == Path::X86 { Lay::Dot4 } else { Lay::Pair }, |j, p| codes[j * k + p], |j, c| sc[j * (k / g) + c]);
            let qf = QuantF::new_as(n, k, false, |j, p| codes[j * k + p], |j| sc[j * (k / g)]);
            if cfg!(target_arch = "aarch64") && path() != Path::F32 {
                let qw = QuantF::new_as(n, k, true, |j, p| codes[j * k + p], |j| sc[j * (k / g)]);
                assert!(qw.gemm(&a_w(m, k), m, None) == enter(Some(&ex), || qw.gemm(&a_w(m, k), m, None)), "wide m{m} n{n} k{k}");
            }
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let one = (q.gemm(&a, m, Some(&bias)), qf.gemm(&a, m, Some(&bias)), gemm(&a, m, &Packed::from_rows(&qf_dense(&qf), n, k), None));
            let three = enter(Some(&ex), || (q.gemm(&a, m, Some(&bias)), qf.gemm(&a, m, Some(&bias)), gemm(&a, m, &Packed::from_rows(&qf_dense(&qf), n, k), None)));
            assert!(one == three, "m{m} n{n} k{k}");
            #[cfg(target_arch = "aarch64")]
            if std::arch::is_aarch64_feature_detected!("dotprod") {
                let q4 = Quant::with_layout(n, k, g, int4, Lay::Dot4, |j, p| codes[j * k + p], |j, c| sc[j * (k / g) + c]);
                let (one, three) = (q4.gemm4(&a, m, Some(&bias), false), enter(Some(&ex), || q4.gemm4(&a, m, Some(&bias), false)));
                assert!(one == three, "sdot m{m} n{n} k{k}");
                // and the same bits as the pair layout's integer kernels
                assert!(one == q.gemm(&a, m, Some(&bias)), "sdot vs pair layout m{m} n{n} k{k}");
            }
        }
    }

    #[cfg(feature = "std")]
    fn a_w(m: usize, k: usize) -> Vec<f32> {
        let mut seed = 5;
        (0..m * k).map(|_| rnd(&mut seed)).collect()
    }

    /// 16-bit activations on the integer kernels against the f32 product of the same int8 weights.
    #[cfg(any(target_arch = "aarch64", all(target_arch = "arm", any(target_os = "android", target_os = "linux"))))]
    #[test]
    fn quantf_wide_matches_f32() {
        if path() == Path::F32 {
            return;
        }
        let mut seed = 3;
        for &(m, n, k) in &[(1, 37, 64), (4, 2080, 512), (3, 5, 16), (9, 33, 96), (70, 192, 2432)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * 127.0) as i8).collect();
            let sc: Vec<f32> = (0..n).map(|_| 0.01 + rnd(&mut seed).abs()).collect();
            let dense: Vec<f32> = (0..n * k).map(|i| codes[i] as f32 * sc[i / k]).collect();
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed) * 3.0).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let q = QuantF::new_as(n, k, true, |j, p| codes[j * k + p], |j| sc[j]);
            let (got, want) = (q.gemm(&a, m, Some(&bias)), gemm(&a, m, &Packed::from_rows(&dense, n, k), Some(&bias)));
            for (i, (g, w)) in got.iter().zip(&want).enumerate() {
                // per activation: half a code of 3 / 32512; times |w| <= 127 sc, sqrt(k) of them (random signs), x8 margin
                let tol = 8.0 * 0.5 * 3.0 / 32512.0 * 127.0 * sc[i % n] * (k as f32).sqrt() + 1e-4 * w.abs();
                assert!((g - w).abs() < tol, "m{m} n{n} k{k}: {g} vs {w} (tol {tol})");
            }
        }
    }

    #[cfg(feature = "std")]
    fn qf_dense(q: &QuantF) -> Vec<f32> {
        let mut s = vec![0f32; q.k * NR];
        let mut d = vec![0f32; q.n * q.k];
        for jp in 0..q.n.div_ceil(NR) {
            let p = Panels::panel(q, jp, &mut s);
            for l in 0..NR.min(q.n - jp * NR) {
                for kk in 0..q.k {
                    d[(jp * NR + l) * q.k + kk] = p[kk * NR + l];
                }
            }
        }
        d
    }

    /// Every x86-64 level gives the bits of the plain Rust (float micro-kernels, integer panels widened).
    #[cfg(all(target_arch = "x86_64", feature = "std"))]
    #[test]
    #[allow(unsafe_code)]
    fn x86_levels_same_bits() {
        let mut seed = 5;
        let lvl = x86();
        for &(m, k) in &[(1, 16), (5, 64), (13, 512), (64, 96), (7, 1536), (30, 48)] {
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let panel: Vec<f32> = (0..k * NR).map(|_| rnd(&mut seed)).collect();
            let init: [f32; NR] = core::array::from_fn(|_| rnd(&mut seed));
            for cols in [16, 5] {
                let stride = 21;
                let mut want = vec![0f32; m * stride];
                rows(&a, k, &panel, &init, &mut want, stride, cols);
                let mut got = vec![0f32; m * stride];
                if lvl >= X86::Avx {
                    unsafe { x86::rows_avx(&a, k, &panel, &init, &mut got, stride, cols) };
                    assert!(got == want, "avx m{m} k{k}");
                }
                if lvl >= X86::Avx512 {
                    got.fill(0.0);
                    unsafe { x86::rows_avx512(&a, k, &panel, &init, &mut got, stride, cols) };
                    assert!(got == want, "avx512 m{m} k{k}");
                }
            }
        }
        // `QuantF`, one or two rows, four panels at a time: the bits of `kernel_q8`
        for &(m, k) in &[(1, 64), (2, 100), (2, 512)] {
            let n = 4 * NR;
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * 127.0) as i8).collect();
            let sc: Vec<f32> = (0..n).map(|_| 0.01 + rnd(&mut seed).abs()).collect();
            let q = QuantF::new(n, k, |j, p| codes[j * k + p], |j| sc[j]);
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let mut want = vec![0f32; m * n];
            for jp in 0..4 {
                let (s, init) = (q.s[jp * NR..(jp + 1) * NR].try_into().unwrap(), bias[jp * NR..(jp + 1) * NR].try_into().unwrap());
                for r in 0..m {
                    let mut t = [[0f32; NR]; 1];
                    kernel_q8::<1>(&a[r * k..(r + 1) * k], k, &q.q[jp * k * NR..(jp + 1) * k * NR], s, init, &mut t);
                    want[r * n + jp * NR..r * n + (jp + 1) * NR].copy_from_slice(&t[0]);
                }
            }
            for l in [X86::Avx, X86::Avx2] {
                if lvl < l {
                    continue;
                }
                let mut got = vec![0f32; m * n];
                let (ap, qp, sp, bp, op) = (a.as_ptr(), q.q.as_ptr(), q.s.as_ptr(), bias.as_ptr(), got.as_mut_ptr());
                unsafe {
                    match (l, m) {
                        (X86::Avx, 1) => x86::q8p_avx::<1>(ap, k, qp, sp, bp, op, n),
                        (X86::Avx, _) => x86::q8p_avx::<2>(ap, k, qp, sp, bp, op, n),
                        (_, 1) => x86::q8p_avx2::<1>(ap, k, qp, sp, bp, op, n),
                        _ => x86::q8p_avx2::<2>(ap, k, qp, sp, bp, op, n),
                    }
                }
                assert!(got.iter().zip(&want).all(|(a, b)| a.to_bits() == b.to_bits()), "q8p {l:?} m{m} k{k}");
            }
        }
        // integer weights widened in registers: the bits of the f32 panels
        for &(m, n, k, g, int4) in &[(1, 8, 64, 64, true), (5, 19, 128, 64, true), (16, 40, 512, 64, true), (3, 13, 512, 512, false), (8, 24, 96, 32, false), (2, 7, 32, 16, true), (11, 1536, 256, 128, true)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * if int4 { 8.0 } else { 127.0 }).floor().clamp(if int4 { -8.0 } else { -127.0 }, if int4 { 7.0 } else { 127.0 }) as i8).collect();
            let scales: Vec<f32> = (0..n * k / g).map(|_| 0.01 + rnd(&mut seed).abs() * 0.05).collect();
            let q = Quant::with_layout(n, k, g, int4, Lay::Pair, |j, p| codes[j * k + p], |j, c| scales[j * (k / g) + c]);
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let mut want = vec![0f32; m * n];
            blocked(&a, &q, Some(&bias), &mut want);
            let np = n.div_ceil(8);
            let mut init = vec![0f32; np.div_ceil(2) * 16];
            init[..n].copy_from_slice(&bias);
            let w = np.div_ceil(2) * 16;
            for l in [X86::Avx2, X86::Avx512] {
                if lvl < l {
                    continue;
                }
                let mut o = vec![0f32; m * w];
                unsafe {
                    if l == X86::Avx2 { x86::quant_avx2(&q, &a, m, &init, 0, np, &mut o, w) } else { x86::quant_avx512(&q, &a, m, &init, 0, np, &mut o, w) }
                }
                for r in 0..m {
                    assert!(o[r * w..r * w + n] == want[r * n..(r + 1) * n], "{l:?} m{m} n{n} k{k} g{g} int4 {int4}");
                }
            }
            if lvl >= X86::Avx2 && m <= SMALL && path() == Path::F32 {
                assert!(q.gemm(&a, m, Some(&bias)) == want, "gemm_small m{m} n{n}");
            }
        }
        for &(k, g, int4) in &[(64, 64, true), (512, 32, true), (96, 32, false), (512, 512, false), (16, 16, true)] {
            let w: Vec<u8> = (0..k * 8).map(|_| (rnd(&mut seed) * 1000.0) as i32 as u8).collect();
            let s: Vec<f32> = (0..k / g * 8).map(|_| rnd(&mut seed)).collect();
            for c0 in [0, 8] {
                let mut want = vec![0f32; k * NR];
                widen8_plain(int4, &w, &s, k, g, &mut want, c0);
                if lvl >= X86::Avx2 {
                    let mut got = vec![0f32; k * NR];
                    unsafe { x86::widen8(int4, &w, &s, k, g, &mut got, c0) };
                    assert!(got.iter().zip(&want).all(|(a, b)| a.to_bits() == b.to_bits()), "widen8 k{k} g{g} int4 {int4}");
                }
            }
        }
    }

    #[test]
    fn quantf_matches_f32() {
        let mut seed = 7;
        for &(m, n, k) in &[(1, 37, 64), (4, 16, 512), (3, 5, 8), (9, 33, 100), (70, 20, 48)] {
            let codes: Vec<i8> = (0..n * k).map(|_| (rnd(&mut seed) * 127.0) as i8).collect();
            let sc: Vec<f32> = (0..n).map(|_| 0.01 + rnd(&mut seed).abs()).collect();
            let q = QuantF::new_as(n, k, false, |j, p| codes[j * k + p], |j| sc[j]);
            let dense: Vec<f32> = (0..n * k).map(|i| codes[i] as f32 * sc[i / k]).collect();
            let a: Vec<f32> = (0..m * k).map(|_| rnd(&mut seed)).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd(&mut seed)).collect();
            let (got, want) = (q.gemm(&a, m, Some(&bias)), gemm(&a, m, &Packed::from_rows(&dense, n, k), Some(&bias)));
            for (g, w) in got.iter().zip(&want) {
                if m > 8 {
                    assert_eq!(g, w);
                } else {
                    assert!((g - w).abs() < 1e-5 * (1.0 + w.abs()) * k as f32, "{g} vs {w}");
                }
            }
        }
    }

    #[test]
    fn neon_activations_and_softmax_match_scalar() {
        let mut inp: Vec<f32> = (-200..=200).map(|i| i as f32 * 0.075).collect();
        inp.resize(inp.len() / 4 * 4, 0.0);

        let mut g = inp.clone();
        gelu_inplace(&mut g);
        for (&x, &y) in inp.iter().zip(&g) {
            let z = x * core::f32::consts::FRAC_1_SQRT_2;
            let t = 1.0 / (1.0 + 0.327_591_1 * z.abs());
            let poly = t * (0.254_829_6 + t * (-0.284_496_74 + t * (1.421_413_7 + t * (-1.453_152 + t * 1.061_405_4))));
            let erf = 1.0 - poly * exp(-z * z);
            let want = 0.5 * x * (1.0 + if z < 0.0 { -erf } else { erf });
            assert!((y - want).abs() < 2e-6, "gelu({x}): got {y}, want {want}");
        }

        let mut sm: Vec<f32> = (0..137).map(|i| (i as f32 * 0.13).sin() * 3.0).collect();
        let max = sm.iter().cloned().fold(f32::MIN, f32::max);
        let exps: Vec<f32> = sm.iter().map(|&v| exp(v - max)).collect();
        let sum: f32 = exps.iter().sum();
        softmax_inplace(&mut sm);
        for (i, (&got, &e)) in sm.iter().zip(&exps).enumerate() {
            let want = e / sum;
            assert!((got - want).abs() < 2e-6, "softmax[{i}]: got {got}, want {want}");
        }

        #[cfg(target_arch = "aarch64")]
        {
            let mut sw = inp.clone();
            swash4(&mut sw);
            for (&x, &y) in inp.iter().zip(&sw) {
                let yy = 4.0 * x - 1.0;
                let sp = yy.max(0.0) + ln(1.0 + exp(-yy.abs()));
                let want = 0.25 * sp - 0.08 * x - 0.078_315_42;
                assert!((y - want).abs() < 2e-6, "swash4({x}): got {y}, want {want}");
            }

            let mut si = inp.clone();
            silu4(&mut si);
            for (&x, &y) in inp.iter().zip(&si) {
                let want = x * sigmoid(x);
                assert!((y - want).abs() < 2e-6, "silu4({x}): got {y}, want {want}");
            }
        }
    }
}
