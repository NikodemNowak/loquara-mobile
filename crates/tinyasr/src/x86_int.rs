//! x86-64 kernels for integer weights x int8 activations (`Path::X86`), a child of `kernels`.
//!
//! Weights are in the `Lay::Dot4` layout: 32 bytes hold 8 outputs x 4 k (int4: x 8 k, the first 4 in the low nibbles),
//! the operand of `vpdpbusd` / `vpmaddubsw` against 4 activation codes of one row broadcast to every 32-bit lane. So a
//! lane is an output: no horizontal sums, one accumulator per row and 8 outputs, and 12 rows fit 16 registers - enough
//! sums in flight to hide the latency of the multiply; with few rows, each has several sums that take turns.
//!
//! Weights are the unsigned operand: int4 nibble + 8 (0..=15), int8 code + 128 (`vpdpbusd` only). What that adds (offset
//! x sum of the row's codes in the group) is in `Act::off`, negative, and every group's sum starts from it. Integer sums
//! are exact in any order, and the float steps are those of the portable kernels (`tile4`): the same bits. (int4: the
//! portable ones multiply the integer sum by 16 and the scale by 1/16; here 16 x goes into the scale, once per group.
//! Powers of two are exact.)

use super::{Quant, X86, absmax, vector, x86};
use alloc::{vec, vec::Vec};
use core::arch::x86_64::*;

/// Rows of int8 codes (quantized as `pack_rows`), per row and group the scale (max / 127) and what the group's integer
/// sum starts from.
pub(super) struct Act {
    pub q: Vec<i8>,
    pub s: Vec<f32>,
    pub off: Vec<i32>,
    k: usize,
    ng: usize,
}

impl Act {
    /// m rows of k values in groups of g, for `kern` and weights of `int4`.
    pub fn new(kern: IntX86, int4: bool, a: &[f32], m: usize, k: usize, g: usize) -> Act {
        crate::prof::prof!("mul: int, activations to int8");
        // plain AVX / AVX2 int8 works on the codes themselves (`sign`)
        let zero = if int4 { 8 } else if matches!(kern, IntX86::AvxVnni | IntX86::Avx512Vnni) { 128 } else { 0 };
        let ng = k / g;
        assert!(g % 16 == 0 && k % g == 0 && a.len() >= m * k);
        let (mut q, mut s, mut off) = (crate::pool::any_i8(m * k), crate::pool::any(m * ng), vec![0i32; m * ng]);
        // SAFETY: a and q hold m rows of k, s and off m x ng (just made); the level was detected on this CPU.
        unsafe {
            match x86() {
                X86::Avx512 => act_avx512(a, m, k, g, &mut q, &mut s, &mut off),
                X86::Avx2 | X86::Avx => act_avx(a, m, k, g, &mut q, &mut s, &mut off),
                X86::Ssse3 => act_sse(a, m, k, g, &mut q, &mut s, &mut off),
                X86::Sse2 => act_plain(a, m, k, g, &mut q, &mut s, &mut off),
            }
        }
        off.iter_mut().for_each(|v| *v *= -zero);
        Act { q, s, off, k, ng }
    }

    /// The buffers, for the next product.
    pub fn give(self) {
        crate::pool::give_i8(self.q);
        crate::pool::give(self.s);
    }
}

/// `act_avx` without AVX (no kernel here runs on such a CPU: only for tests and to be complete).
fn act_plain(a: &[f32], m: usize, k: usize, g: usize, q: &mut [i8], s: &mut [f32], sum: &mut [i32]) {
    let ng = k / g;
    vector(#[inline(always)] || {
        for i in 0..m * ng {
            let x = &a[i * g..(i + 1) * g];
            let max = absmax(x);
            let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
            sum[i] = 0;
            for (o, v) in q[i * g..(i + 1) * g].iter_mut().zip(x) {
                let r = v * inv;
                *o = (r + 0.5f32.copysign(r)) as i8;
                sum[i] += *o as i32;
            }
            s[i] = max / 127.0;
        }
    });
}

/// Per group (g a multiple of 16) absmax (NaN skipped, as `max`), codes rounded half away from zero and truncated
/// (`vcvttps2dq`: the same integers as `quant8`, |v| <= 127.5), their sum.
#[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx2,fma")]
pub(super) unsafe fn act_avx512(a: &[f32], m: usize, k: usize, g: usize, q: &mut [i8], s: &mut [f32], sum: &mut [i32]) {
    let ng = k / g;
    assert!(g % 16 == 0 && a.len() >= m * k && q.len() >= m * k && s.len() >= m * ng && sum.len() >= m * ng);
    // SAFETY: every access is inside the m x k (q, a) and m x ng (s, sum) asserted above.
    unsafe {
        let (ap, qp) = (a.as_ptr(), q.as_mut_ptr());
        let (half, sign) = (_mm512_set1_ps(0.5), _mm512_set1_ps(-0.0));
        for i in 0..m * ng {
            let x = ap.add(i * g);
            let mut mx = _mm512_setzero_ps();
            for j in (0..g).step_by(16) {
                // max(v, mx) is mx when v is NaN
                mx = _mm512_max_ps(_mm512_andnot_ps(sign, _mm512_loadu_ps(x.add(j))), mx);
            }
            let max = _mm512_reduce_max_ps(mx);
            let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
            let vi = _mm512_set1_ps(inv);
            let mut sm = _mm512_setzero_si512();
            for j in (0..g).step_by(16) {
                let r = _mm512_mul_ps(_mm512_loadu_ps(x.add(j)), vi);
                let y = _mm512_add_ps(r, _mm512_or_ps(half, _mm512_and_ps(r, sign)));
                let t = _mm512_cvttps_epi32(y);
                sm = _mm512_add_epi32(sm, t);
                _mm_storeu_si128(qp.add(i * g + j) as *mut _, _mm512_cvtepi32_epi8(t));
            }
            *s.get_unchecked_mut(i) = max / 127.0;
            *sum.get_unchecked_mut(i) = _mm512_reduce_add_epi32(sm);
        }
    }
}

/// `act_avx` on xmm, for CPUs without AVX. SSE2 only.
unsafe fn act_sse(a: &[f32], m: usize, k: usize, g: usize, q: &mut [i8], s: &mut [f32], sum: &mut [i32]) {
    let ng = k / g;
    assert!(g % 16 == 0 && a.len() >= m * k && q.len() >= m * k && s.len() >= m * ng && sum.len() >= m * ng);
    // SAFETY: as `act_avx512`.
    unsafe {
        let (ap, qp) = (a.as_ptr(), q.as_mut_ptr());
        let (half, sign) = (_mm_set1_ps(0.5), _mm_set1_ps(-0.0));
        for i in 0..m * ng {
            let x = ap.add(i * g);
            let mut mx = [_mm_setzero_ps(); 4];
            for j in (0..g).step_by(16) {
                for h in 0..4 {
                    mx[h] = _mm_max_ps(_mm_andnot_ps(sign, _mm_loadu_ps(x.add(j + 4 * h))), mx[h]);
                }
            }
            let m4 = _mm_max_ps(_mm_max_ps(mx[0], mx[1]), _mm_max_ps(mx[2], mx[3]));
            let m2 = _mm_max_ps(m4, _mm_movehl_ps(m4, m4));
            let max = _mm_cvtss_f32(_mm_max_ss(m2, _mm_shuffle_ps::<1>(m2, m2)));
            let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
            let vi = _mm_set1_ps(inv);
            let mut s4 = _mm_setzero_si128();
            for j in (0..g).step_by(16) {
                let mut t = [_mm_setzero_si128(); 4];
                for h in 0..4 {
                    let r = _mm_mul_ps(_mm_loadu_ps(x.add(j + 4 * h)), vi);
                    t[h] = _mm_cvttps_epi32(_mm_add_ps(r, _mm_or_ps(half, _mm_and_ps(r, sign))));
                }
                s4 = _mm_add_epi32(s4, _mm_add_epi32(_mm_add_epi32(t[0], t[1]), _mm_add_epi32(t[2], t[3])));
                let p8 = _mm_packs_epi16(_mm_packs_epi32(t[0], t[1]), _mm_packs_epi32(t[2], t[3]));
                _mm_storeu_si128(qp.add(i * g + j) as *mut _, p8);
            }
            *s.get_unchecked_mut(i) = max / 127.0;
            let s2 = _mm_add_epi32(s4, _mm_unpackhi_epi64(s4, s4));
            *sum.get_unchecked_mut(i) = _mm_cvtsi128_si32(_mm_add_epi32(s2, _mm_shuffle_epi32::<1>(s2)));
        }
    }
}

/// `act_avx512` on AVX (integer steps on xmm halves).
#[target_feature(enable = "avx")]
pub(super) unsafe fn act_avx(a: &[f32], m: usize, k: usize, g: usize, q: &mut [i8], s: &mut [f32], sum: &mut [i32]) {
    let ng = k / g;
    assert!(g % 16 == 0 && a.len() >= m * k && q.len() >= m * k && s.len() >= m * ng && sum.len() >= m * ng);
    // SAFETY: as `act_avx512`.
    unsafe {
        let (ap, qp) = (a.as_ptr(), q.as_mut_ptr());
        let (half, sign) = (_mm256_set1_ps(0.5), _mm256_set1_ps(-0.0));
        for i in 0..m * ng {
            let x = ap.add(i * g);
            let mut mx = [_mm256_setzero_ps(); 2];
            for j in (0..g).step_by(16) {
                for h in 0..2 {
                    mx[h] = _mm256_max_ps(_mm256_andnot_ps(sign, _mm256_loadu_ps(x.add(j + 8 * h))), mx[h]);
                }
            }
            // every lane is a non-NaN value >= 0: the maximum in any order
            let m8 = _mm256_max_ps(mx[0], mx[1]);
            let m4 = _mm_max_ps(_mm256_castps256_ps128(m8), _mm256_extractf128_ps::<1>(m8));
            let m2 = _mm_max_ps(m4, _mm_movehl_ps(m4, m4));
            let max = _mm_cvtss_f32(_mm_max_ss(m2, _mm_shuffle_ps::<1>(m2, m2)));
            let inv = if max > 0.0 { 127.0 / max } else { 0.0 };
            let vi = _mm256_set1_ps(inv);
            let mut s4 = _mm_setzero_si128();
            let ones = _mm_set1_epi16(1);
            for j in (0..g).step_by(16) {
                // codes 0..4, 4..8, 8..12, 12..16
                let mut t = [_mm_setzero_si128(); 4];
                for h in 0..2 {
                    let r = _mm256_mul_ps(_mm256_loadu_ps(x.add(j + 8 * h)), vi);
                    let c = _mm256_cvttps_epi32(_mm256_add_ps(r, _mm256_or_ps(half, _mm256_and_ps(r, sign))));
                    (t[2 * h], t[2 * h + 1]) = (_mm256_castsi256_si128(c), _mm256_extractf128_si256::<1>(c));
                }
                // int32 -> int16 -> int8; |t| <= 127
                let (p0, p1) = (_mm_packs_epi32(t[0], t[1]), _mm_packs_epi32(t[2], t[3]));
                s4 = _mm_add_epi32(s4, _mm_madd_epi16(_mm_add_epi16(p0, p1), ones));
                _mm_storeu_si128(qp.add(i * g + j) as *mut _, _mm_packs_epi16(p0, p1));
            }
            *s.get_unchecked_mut(i) = max / 127.0;
            let s2 = _mm_add_epi32(s4, _mm_unpackhi_epi64(s4, s4));
            *sum.get_unchecked_mut(i) = _mm_cvtsi128_si32(_mm_add_epi32(s2, _mm_shuffle_epi32::<1>(s2)));
        }
    }
}

/// The x86-64 integer kernel of this CPU (`Path::X86`).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum IntX86 {
    /// SSSE3 without AVX: the AVX kernel's integer steps, float on xmm.
    Ssse3,
    /// AVX without AVX2 (Sandy Bridge, Ivy Bridge, Bulldozer): `vpmaddubsw` + `vpmaddwd` on xmm.
    Avx,
    /// AVX2: `vpmaddubsw` (unsigned weight x signed activation pairs into int16) + `vpmaddwd`.
    Avx2,
    /// AVX-VNNI (Alder Lake, Zen 5 on): `vpdpbusd` on ymm.
    AvxVnni,
    /// AVX-512 VNNI (Ice Lake, Zen 4 on): `vpdpbusd` on zmm.
    Avx512Vnni,
}

pub fn int_x86() -> IntX86 {
    #[cfg(feature = "std")]
    {
        static K: std::sync::OnceLock<IntX86> = std::sync::OnceLock::new();
        *K.get_or_init(|| {
            use std::arch::is_x86_feature_detected as has;
            let lvl = x86();
            let forced = std::env::var("TINYASR_INT_X86");
            if lvl >= X86::Avx512 && has!("avx512vnni") && forced.as_deref().is_err() {
                IntX86::Avx512Vnni
            } else if lvl >= X86::Avx2 && has!("avxvnni") && forced.as_deref() != Ok("avx2") {
                IntX86::AvxVnni
            } else if lvl >= X86::Avx2 {
                IntX86::Avx2
            } else if lvl >= X86::Avx {
                IntX86::Avx
            } else {
                IntX86::Ssse3
            }
        })
    }
    #[cfg(not(feature = "std"))]
    if cfg!(all(target_feature = "avx512f", target_feature = "avx512bw", target_feature = "avx512dq", target_feature = "avx512vl", target_feature = "avx512vnni")) {
        IntX86::Avx512Vnni
    } else if cfg!(all(target_feature = "avxvnni", target_feature = "avx2", target_feature = "fma")) {
        IntX86::AvxVnni
    } else if cfg!(all(target_feature = "avx2", target_feature = "fma")) {
        IntX86::Avx2
    } else if cfg!(target_feature = "avx") {
        IntX86::Avx
    } else {
        IntX86::Ssse3
    }
}

/// Rows per kernel call at most.
const MR: usize = 12;

/// What one kernel call multiplies: R rows of codes x one panel (AVX-512: two).
#[derive(Clone, Copy)]
struct Tile {
    q: *const i8,     // R rows of k codes
    s: *const f32,    // their ng scales
    off: *const i32,  // and what their sums start from
    k: usize,
    ng: usize,
    g: usize,
    w: *const u8,     // the panel, pb bytes (AVX-512: and the one after it, if `cols` > 8)
    pb: usize,
    sw: *const f32,   // its ng x 8 scales
    init: *const f32, // 8 per panel, added last
    o: *mut f32,      // row r at r * stride: `cols` values
    stride: usize,
    cols: usize,
}

type Kern = unsafe fn(Tile);

/// The first `cols` of the 8 sums of every row, + init.
#[inline(always)]
unsafe fn store<const R: usize>(t: &Tile, f: &[__m256; R]) {
    // SAFETY: the caller's tile (`Tile`).
    unsafe {
        let init = _mm256_loadu_ps(t.init);
        for r in 0..R {
            let v = _mm256_add_ps(f[r], init);
            let op = t.o.add(r * t.stride);
            if t.cols >= 8 {
                _mm256_storeu_ps(op, v);
            } else {
                let mut part = [0f32; 8];
                _mm256_storeu_ps(part.as_mut_ptr(), v);
                core::ptr::copy_nonoverlapping(part.as_ptr(), op, t.cols);
            }
        }
    }
}

/// Four codes of row r at kk, in every 32-bit lane.
#[inline(always)]
unsafe fn codes(t: &Tile, r: usize, kk: usize) -> __m256i {
    // SAFETY: kk + 4 <= k, r < R (the callers' loops).
    unsafe { _mm256_castps_si256(_mm256_broadcast_ss(&*(t.q.add(r * t.k + kk) as *const f32))) }
}

/// Group c of every row: f + d as f32 x (row scale x output scale).
#[inline(always)]
unsafe fn group_end<const R: usize, const INT4: bool>(t: &Tile, c: usize, d: &[__m256i; R], f: &mut [__m256; R]) {
    // SAFETY: c < ng: the scales of the tile.
    unsafe {
        let sw = _mm256_loadu_ps(t.sw.add(c * 8));
        let sw = if INT4 { _mm256_mul_ps(sw, _mm256_set1_ps(16.0)) } else { sw };
        for r in 0..R {
            let sa = _mm256_broadcast_ss(&*t.s.add(r * t.ng + c));
            f[r] = _mm256_add_ps(f[r], _mm256_mul_ps(_mm256_cvtepi32_ps(d[r]), _mm256_mul_ps(sa, sw)));
        }
    }
}

/// R rows x one panel on AVX-VNNI. Few rows: U sums per row take turns, so that the `vpdpbusd` (5 cycles, 2 a cycle)
/// are not one chain.
#[target_feature(enable = "avxvnni,avx2,fma")]
unsafe fn vnni256<const R: usize, const U: usize, const INT4: bool>(t: Tile) {
    // k-steps per 32 bytes, products per 32 bytes and row, 32-byte steps before the sums start over
    let (ks, per) = if INT4 { (8, 2) } else { (4, 1) };
    let turn = (U / per).max(1);
    let (turns, rest) = (t.g / ks / turn, t.g / ks % turn);
    // SAFETY: the caller's tile: ng groups of g / ks steps of 32 bytes in the panel, 4 ks codes in every row.
    unsafe {
        let (m0f, m88, m80) = (_mm256_set1_epi8(0x0f), _mm256_set1_epi8(0x88u8 as i8), _mm256_set1_epi8(0x80u8 as i8));
        let mut f = [_mm256_setzero_ps(); R];
        let mut w = t.w;
        // rows 0, 4 and 8: the others are 1, 2 or 3 rows from one of them, which an address can hold
        let mut q: [*const i8; 3] = core::array::from_fn(|i| t.q.wrapping_add(4 * i * t.k));
        for c in 0..t.ng {
            let mut acc = [[_mm256_setzero_si256(); U]; R];
            for r in 0..R {
                acc[r][0] = _mm256_set1_epi32(*t.off.add(r * t.ng + c));
            }
            // the next 32 bytes into the sums u, u + 1
            macro_rules! step {
                ($u:expr) => {{
                    let u = $u;
                    let a = |r: usize, at: usize| {
                        _mm256_castps_si256(_mm256_broadcast_ss(&*(q[r / 4].add(r % 4 * t.k + at) as *const f32)))
                    };
                    let v = _mm256_loadu_si256(w as *const _);
                    if INT4 {
                        let v = _mm256_xor_si256(v, m88);
                        let (lo, hi) = (_mm256_and_si256(v, m0f), _mm256_and_si256(_mm256_srli_epi16::<4>(v), m0f));
                        for r in 0..R {
                            acc[r][u % U] = _mm256_dpbusd_avx_epi32(acc[r][u % U], lo, a(r, 0));
                            acc[r][(u + 1) % U] = _mm256_dpbusd_avx_epi32(acc[r][(u + 1) % U], hi, a(r, 4));
                        }
                    } else {
                        let v = _mm256_xor_si256(v, m80);
                        for r in 0..R {
                            acc[r][u % U] = _mm256_dpbusd_avx_epi32(acc[r][u % U], v, a(r, 0));
                        }
                    }
                    w = w.add(32);
                    for q in &mut q {
                        *q = q.wrapping_add(ks);
                    }
                }};
            }
            for _ in 0..turns {
                for i in 0..turn {
                    step!(i * per);
                }
            }
            if turn > 1 {
                for _ in 0..rest {
                    step!(0);
                }
            }
            let d = core::array::from_fn(|r| acc[r][1..].iter().fold(acc[r][0], |a, b| _mm256_add_epi32(a, *b)));
            group_end::<R, INT4>(&t, c, &d, &mut f);
        }
        store(&t, &f);
    }
}

/// R rows x one panel on AVX2. int4: `vpmaddubsw` sums kept in int16 over up to 32 k (8 x 2 x 15 x 127 < 2^15). int8:
/// w + 128 would overflow that int16, so |w| x (a with w's sign) instead (pairs <= 2 x 128 x 127 < 2^15). The sums are
/// plain adds (1 cycle): one per row is enough.
#[target_feature(enable = "avx2,fma")]
unsafe fn avx2<const R: usize, const U: usize, const INT4: bool>(t: Tile) {
    // SAFETY: as `vnni256`.
    unsafe {
        let (m0f, m88, ones) = (_mm256_set1_epi8(0x0f), _mm256_set1_epi8(0x88u8 as i8), _mm256_set1_epi16(1));
        let mut f = [_mm256_setzero_ps(); R];
        for c in 0..t.ng {
            let mut acc: [__m256i; R] = core::array::from_fn(|r| _mm256_set1_epi32(*t.off.add(r * t.ng + c)));
            if INT4 {
                let (mut b, end) = (c * t.g / 8, (c + 1) * t.g / 8);
                while b < end {
                    let be = (b + 4).min(end);
                    let mut s16 = [_mm256_setzero_si256(); R];
                    for b in b..be {
                        let v = _mm256_xor_si256(_mm256_loadu_si256(t.w.add(b * 32) as *const _), m88);
                        let (lo, hi) = (_mm256_and_si256(v, m0f), _mm256_and_si256(_mm256_srli_epi16::<4>(v), m0f));
                        for r in 0..R {
                            s16[r] = _mm256_add_epi16(s16[r], _mm256_maddubs_epi16(lo, codes(&t, r, b * 8)));
                            s16[r] = _mm256_add_epi16(s16[r], _mm256_maddubs_epi16(hi, codes(&t, r, b * 8 + 4)));
                        }
                    }
                    for r in 0..R {
                        acc[r] = _mm256_add_epi32(acc[r], _mm256_madd_epi16(s16[r], ones));
                    }
                    b = be;
                }
            } else {
                for b in c * t.g / 4..(c + 1) * t.g / 4 {
                    let v = _mm256_loadu_si256(t.w.add(b * 32) as *const _);
                    let va = _mm256_abs_epi8(v);
                    for r in 0..R {
                        let d = _mm256_maddubs_epi16(va, _mm256_sign_epi8(codes(&t, r, b * 4), v));
                        acc[r] = _mm256_add_epi32(acc[r], _mm256_madd_epi16(d, ones));
                    }
                }
            }
            group_end::<R, INT4>(&t, c, &acc, &mut f);
        }
        store(&t, &f);
    }
}

/// `avx2` on AVX without AVX2: the integer steps on xmm, half a panel (4 outputs) after the other.
#[target_feature(enable = "avx")]
unsafe fn avx<const R: usize, const U: usize, const INT4: bool>(t: Tile) {
    // SAFETY: as `vnni256`; a k-step's 32 bytes are two halves of 16.
    unsafe {
        let (m0f, m88, ones) = (_mm_set1_epi8(0x0f), _mm_set1_epi8(0x88u8 as i8), _mm_set1_epi16(1));
        let codes = |r: usize, kk: usize| _mm_castps_si128(_mm_broadcast_ss(&*(t.q.add(r * t.k + kk) as *const f32)));
        let mut f = [_mm256_setzero_ps(); R];
        for c in 0..t.ng {
            let mut acc = [[_mm_setzero_si128(); R]; 2];
            for (h, acc) in acc.iter_mut().enumerate() {
                let w = t.w.add(16 * h);
                *acc = core::array::from_fn(|r| _mm_set1_epi32(*t.off.add(r * t.ng + c)));
                if INT4 {
                    let (mut b, end) = (c * t.g / 8, (c + 1) * t.g / 8);
                    while b < end {
                        let be = (b + 4).min(end);
                        let mut s16 = [_mm_setzero_si128(); R];
                        for b in b..be {
                            let v = _mm_xor_si128(_mm_loadu_si128(w.add(b * 32) as *const _), m88);
                            let (lo, hi) = (_mm_and_si128(v, m0f), _mm_and_si128(_mm_srli_epi16::<4>(v), m0f));
                            for r in 0..R {
                                s16[r] = _mm_add_epi16(s16[r], _mm_maddubs_epi16(lo, codes(r, b * 8)));
                                s16[r] = _mm_add_epi16(s16[r], _mm_maddubs_epi16(hi, codes(r, b * 8 + 4)));
                            }
                        }
                        for r in 0..R {
                            acc[r] = _mm_add_epi32(acc[r], _mm_madd_epi16(s16[r], ones));
                        }
                        b = be;
                    }
                } else {
                    for b in c * t.g / 4..(c + 1) * t.g / 4 {
                        let v = _mm_loadu_si128(w.add(b * 32) as *const _);
                        let va = _mm_abs_epi8(v);
                        for r in 0..R {
                            acc[r] = _mm_add_epi32(acc[r], _mm_madd_epi16(_mm_maddubs_epi16(va, _mm_sign_epi8(codes(r, b * 4), v)), ones));
                        }
                    }
                }
            }
            let d = core::array::from_fn(|r| _mm256_set_m128i(acc[1][r], acc[0][r]));
            group_end::<R, INT4>(&t, c, &d, &mut f);
        }
        store(&t, &f);
    }
}

/// The first `cols` of 4 sums, + init.
#[inline(always)]
unsafe fn store4<const R: usize>(t: &Tile, h: usize, f: &[__m128; R]) {
    // SAFETY: the caller's tile (`Tile`).
    unsafe {
        let init = _mm_loadu_ps(t.init.add(4 * h));
        let cols = t.cols.saturating_sub(4 * h);
        for r in 0..R {
            let v = _mm_add_ps(f[r], init);
            let op = t.o.add(r * t.stride + 4 * h);
            if cols >= 4 {
                _mm_storeu_ps(op, v);
            } else if cols > 0 {
                let mut part = [0f32; 4];
                _mm_storeu_ps(part.as_mut_ptr(), v);
                core::ptr::copy_nonoverlapping(part.as_ptr(), op, cols);
            }
        }
    }
}

/// `avx` without AVX: integer steps on xmm (SSSE3), float steps on xmm.
#[target_feature(enable = "ssse3")]
unsafe fn ssse3<const R: usize, const U: usize, const INT4: bool>(t: Tile) {
    // SAFETY: as `avx`; codes are 4 bytes broadcast with `set1`, not `broadcast_ss`.
    unsafe {
        let (m0f, m88, ones) = (_mm_set1_epi8(0x0f), _mm_set1_epi8(0x88u8 as i8), _mm_set1_epi16(1));
        let codes = |r: usize, kk: usize| _mm_set1_epi32((t.q.add(r * t.k + kk) as *const i32).read_unaligned());
        let mut f = [[_mm_setzero_ps(); R]; 2];
        for c in 0..t.ng {
            let mut acc = [[_mm_setzero_si128(); R]; 2];
            for (h, acc) in acc.iter_mut().enumerate() {
                let w = t.w.add(16 * h);
                *acc = core::array::from_fn(|r| _mm_set1_epi32(*t.off.add(r * t.ng + c)));
                if INT4 {
                    let (mut b, end) = (c * t.g / 8, (c + 1) * t.g / 8);
                    while b < end {
                        let be = (b + 4).min(end);
                        let mut s16 = [_mm_setzero_si128(); R];
                        for b in b..be {
                            let v = _mm_xor_si128(_mm_loadu_si128(w.add(b * 32) as *const _), m88);
                            let (lo, hi) = (_mm_and_si128(v, m0f), _mm_and_si128(_mm_srli_epi16::<4>(v), m0f));
                            for r in 0..R {
                                s16[r] = _mm_add_epi16(s16[r], _mm_maddubs_epi16(lo, codes(r, b * 8)));
                                s16[r] = _mm_add_epi16(s16[r], _mm_maddubs_epi16(hi, codes(r, b * 8 + 4)));
                            }
                        }
                        for r in 0..R {
                            acc[r] = _mm_add_epi32(acc[r], _mm_madd_epi16(s16[r], ones));
                        }
                        b = be;
                    }
                } else {
                    for b in c * t.g / 4..(c + 1) * t.g / 4 {
                        let v = _mm_loadu_si128(w.add(b * 32) as *const _);
                        let va = _mm_abs_epi8(v);
                        for r in 0..R {
                            acc[r] = _mm_add_epi32(acc[r], _mm_madd_epi16(_mm_maddubs_epi16(va, _mm_sign_epi8(codes(r, b * 4), v)), ones));
                        }
                    }
                }
            }
            for h in 0..2 {
                let mut sw = _mm_loadu_ps(t.sw.add(c * 8 + 4 * h));
                if INT4 {
                    sw = _mm_mul_ps(sw, _mm_set1_ps(16.0));
                }
                for r in 0..R {
                    let sa = _mm_set1_ps(*t.s.add(r * t.ng + c));
                    f[h][r] = _mm_add_ps(f[h][r], _mm_mul_ps(_mm_cvtepi32_ps(acc[h][r]), _mm_mul_ps(sa, sw)));
                }
            }
        }
        store4::<R>(&t, 0, &f[0]);
        store4::<R>(&t, 1, &f[1]);
    }
}

/// `vnni256` on AVX-512 VNNI: R rows x two panels. A last panel without a second one pairs with itself (`cols` stops
/// before its copy).
#[target_feature(enable = "avx512f,avx512bw,avx512dq,avx512vl,avx512vnni,avx2,fma")]
unsafe fn vnni512<const R: usize, const U: usize, const INT4: bool>(t: Tile) {
    let (ks, per) = if INT4 { (8, 2) } else { (4, 1) };
    // SAFETY: as `vnni256`; the second panel only when `cols` reaches it.
    unsafe {
        let (m0f, m88, m80) = (_mm512_set1_epi8(0x0f), _mm512_set1_epi8(0x88u8 as i8), _mm512_set1_epi8(0x80u8 as i8));
        let codes = |r: usize, kk: usize| _mm512_set1_epi32((t.q.add(r * t.k + kk) as *const i32).read_unaligned());
        let two = (t.cols > 8) as usize;
        let mut f = [_mm512_setzero_ps(); R];
        for c in 0..t.ng {
            let mut acc = [[_mm512_setzero_si512(); U]; R];
            for r in 0..R {
                acc[r][0] = _mm512_set1_epi32(*t.off.add(r * t.ng + c));
            }
            macro_rules! step {
                ($b:expr, $u:expr) => {{
                    let (b, u) = ($b, $u);
                    let w = |panel: usize| _mm256_loadu_si256(t.w.add(panel * t.pb + b * 32) as *const _);
                    let v = _mm512_inserti64x4::<1>(_mm512_castsi256_si512(w(0)), w(two));
                    if INT4 {
                        let v = _mm512_xor_si512(v, m88);
                        let (lo, hi) = (_mm512_and_si512(v, m0f), _mm512_and_si512(_mm512_srli_epi16::<4>(v), m0f));
                        for r in 0..R {
                            acc[r][u % U] = _mm512_dpbusd_epi32(acc[r][u % U], lo, codes(r, b * 8));
                            acc[r][(u + 1) % U] = _mm512_dpbusd_epi32(acc[r][(u + 1) % U], hi, codes(r, b * 8 + 4));
                        }
                    } else {
                        let v = _mm512_xor_si512(v, m80);
                        for r in 0..R {
                            acc[r][u % U] = _mm512_dpbusd_epi32(acc[r][u % U], v, codes(r, b * 4));
                        }
                    }
                }};
            }
            let (mut b, end) = (c * t.g / ks, (c + 1) * t.g / ks);
            let turn = (U / per).max(1);
            while b + turn <= end {
                for i in 0..turn {
                    step!(b + i, i * per);
                }
                b += turn;
            }
            while b < end {
                step!(b, 0);
                b += 1;
            }
            let s = |panel: usize| _mm256_loadu_ps(t.sw.add((panel * t.ng + c) * 8));
            let sw = _mm512_insertf32x8::<1>(_mm512_castps256_ps512(s(0)), s(two));
            let sw = if INT4 { _mm512_mul_ps(sw, _mm512_set1_ps(16.0)) } else { sw };
            for r in 0..R {
                let d = acc[r][1..].iter().fold(acc[r][0], |a, b| _mm512_add_epi32(a, *b));
                let sa = _mm512_set1_ps(*t.s.add(r * t.ng + c));
                f[r] = _mm512_add_ps(f[r], _mm512_mul_ps(_mm512_cvtepi32_ps(d), _mm512_mul_ps(sa, sw)));
            }
        }
        let mask = ((1u32 << t.cols.min(16)) - 1) as __mmask16;
        let init = _mm512_maskz_loadu_ps(mask, t.init);
        for r in 0..R {
            _mm512_mask_storeu_ps(t.o.add(r * t.stride), mask, _mm512_add_ps(f[r], init));
        }
    }
}

/// [int8 weights, int4 weights] x rows - 1 -> the kernel, with the sums per row (U) that suit so many rows.
macro_rules! kernels {
    ($name:ident; $($r:literal: $u:literal,)*) => {
        [[$($name::<$r, $u, false> as Kern),*], [$($name::<$r, $u, true> as Kern),*]]
    };
}
static VNNI256: [[Kern; MR]; 2] = kernels!(vnni256; 1: 8, 2: 4, 3: 4, 4: 2, 5: 2, 6: 2, 7: 1, 8: 1, 9: 1, 10: 1, 11: 1, 12: 1,);
static VNNI512: [[Kern; MR]; 2] = kernels!(vnni512; 1: 8, 2: 4, 3: 4, 4: 4, 5: 2, 6: 2, 7: 2, 8: 2, 9: 1, 10: 1, 11: 1, 12: 1,);
static AVX2: [[Kern; MR]; 2] = kernels!(avx2; 1: 1, 2: 1, 3: 1, 4: 1, 5: 1, 6: 1, 7: 1, 8: 1, 9: 1, 10: 1, 11: 1, 12: 1,);
static AVX: [[Kern; MR]; 2] = kernels!(avx; 1: 1, 2: 1, 3: 1, 4: 1, 5: 1, 6: 1, 7: 1, 8: 1, 9: 1, 10: 1, 11: 1, 12: 1,);
static SSSE3: [[Kern; MR]; 2] = kernels!(ssse3; 1: 1, 2: 1, 3: 1, 4: 1, 5: 1, 6: 1, 7: 1, 8: 1, 9: 1, 10: 1, 11: 1, 12: 1,);

/// Panels jp0..jp1 of q times all rows of `act` into o (row r at r * stride, panel jp at (jp - jp0) * 8, the first
/// `cols` columns), + init (bias per output).
#[allow(clippy::too_many_arguments)]
pub(super) fn int(kern: IntX86, q: &Quant, act: &Act, init: &[f32], jp0: usize, jp1: usize, cols: usize, o: &mut [f32], stride: usize) {
    let m = act.q.len() / act.k;
    assert!(m == 0 || o.len() >= (m - 1) * stride + cols);
    // SAFETY: o holds the m rows of cols values (asserted).
    unsafe { int_raw(kern, q, act, init, jp0, jp1, cols, o.as_mut_ptr(), stride) }
}

/// One int4 panel from 8 rows as in the model file (codes offset by 8, two per byte, low nibble first): what
/// `Quant::rows_with_layout` makes of them for `Lay::Dot4`.
#[target_feature(enable = "avx2")]
fn unpack(rows: [&[u8]; 8], to: &mut [i8]) {
    let bytes = rows[0].len();
    assert!(rows.iter().all(|r| r.len() == bytes) && to.len() == 8 * bytes);
    let (low, off) = (_mm256_set1_epi8(15), _mm256_set1_epi8(-0x78)); // -0x78: both nibbles ^ 8
    // codes 0 2 4 6 (or 1 3 5 7) of every 8 to 0 4 2 6, then each pair to one byte
    let order = _mm256_broadcastsi128_si256(_mm_setr_epi8(0, 2, 1, 3, 4, 6, 5, 7, 8, 10, 9, 11, 12, 14, 13, 15));
    let pair = _mm256_set1_epi16(0x1001);
    let nibbles = |v: __m256i| {
        let v = _mm256_xor_si256(v, off);
        let even = _mm256_maddubs_epi16(_mm256_shuffle_epi8(_mm256_and_si256(v, low), order), pair);
        let odd = _mm256_maddubs_epi16(_mm256_shuffle_epi8(_mm256_and_si256(_mm256_srli_epi16::<4>(v), low), order), pair);
        _mm256_or_si256(even, _mm256_slli_epi16::<8>(odd))
    };
    let whole = bytes / 32 * 32;
    for (at, to) in (0..whole).step_by(32).zip(to.chunks_exact_mut(256)) {
        // SAFETY: at + 32 <= bytes of every row.
        let v: [__m256i; 8] = core::array::from_fn(|o| nibbles(unsafe { _mm256_loadu_si256(rows[o].as_ptr().add(at) as *const _) }));
        // 8 x 8 words, transposed
        let a: [__m256i; 8] = [
            _mm256_unpacklo_epi32(v[0], v[1]), _mm256_unpackhi_epi32(v[0], v[1]),
            _mm256_unpacklo_epi32(v[2], v[3]), _mm256_unpackhi_epi32(v[2], v[3]),
            _mm256_unpacklo_epi32(v[4], v[5]), _mm256_unpackhi_epi32(v[4], v[5]),
            _mm256_unpacklo_epi32(v[6], v[7]), _mm256_unpackhi_epi32(v[6], v[7]),
        ];
        let b: [__m256i; 8] = [
            _mm256_unpacklo_epi64(a[0], a[2]), _mm256_unpackhi_epi64(a[0], a[2]),
            _mm256_unpacklo_epi64(a[1], a[3]), _mm256_unpackhi_epi64(a[1], a[3]),
            _mm256_unpacklo_epi64(a[4], a[6]), _mm256_unpackhi_epi64(a[4], a[6]),
            _mm256_unpacklo_epi64(a[5], a[7]), _mm256_unpackhi_epi64(a[5], a[7]),
        ];
        for i in 0..4 {
            let (lo, hi) = (_mm256_permute2x128_si256::<0x20>(b[i], b[i + 4]), _mm256_permute2x128_si256::<0x31>(b[i], b[i + 4]));
            // SAFETY: to is 256 bytes.
            unsafe {
                _mm256_storeu_si256(to.as_mut_ptr().add(32 * i) as *mut _, lo);
                _mm256_storeu_si256(to.as_mut_ptr().add(32 * (i + 4)) as *mut _, hi);
            }
        }
    }
    // the rest (k not a multiple of 64), 8 codes at a time
    for at in (whole..bytes).step_by(4) {
        for (o, r) in rows.iter().enumerate() {
            let c = |i: usize| (r[at + i / 2] >> (i % 2 * 4) & 15) ^ 8;
            for i in 0..4 {
                to[at * 8 + o * 4 + i] = (c(i) | c(i + 4) << 4) as i8;
            }
        }
    }
}

/// `int` into a raw o: tasks writing disjoint columns of the same rows.
///
/// # Safety
/// o must be valid for writes of the m rows of `cols` values (row r at r * stride), not read or written by anyone
/// else meanwhile.
#[allow(clippy::too_many_arguments)]
pub(super) unsafe fn int_raw(kern: IntX86, q: &Quant, act: &Act, init: &[f32], jp0: usize, jp1: usize, cols: usize, o: *mut f32, stride: usize) {
    let (k, g) = (q.k, q.group);
    let (ng, pb) = (k / g, q.panel_bytes());
    let m = act.q.len() / k;
    assert!(q.lay == super::Lay::Dot4 && act.k == k && act.ng == ng && act.s.len() >= m * ng && act.off.len() >= m * ng);
    assert!(jp1 <= q.n.div_ceil(8) && init.len() >= jp1 * 8 && cols <= (jp1 - jp0) * 8 && q.s.len() >= jp1 * ng * 8);
    // weights left in the model file: a panel at a time (AVX-512: two) into here
    #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
    let file = q.file.as_ref().map(|f| f.bytes());
    #[cfg(not(all(feature = "std", any(windows, unix))))]
    let file: Option<&[u8]> = None;
    match file {
        Some(f) => assert!(q.int4 && x86() >= X86::Avx2 && f.len() >= q.n * k / 2),
        None => assert!(q.w.len() >= jp1 * pb),
    }
    let mut open = crate::pool::any_i8(if file.is_some() { 2 * pb } else { 0 });
    let (table, per) = match kern {
        IntX86::Avx512Vnni => (&VNNI512, 2),
        IntX86::AvxVnni => (&VNNI256, 1),
        IntX86::Avx2 => (&AVX2, 1),
        IntX86::Avx => (&AVX, 1),
        IntX86::Ssse3 => (&SSSE3, 1),
    };
    let table = &table[q.int4 as usize];
    // the rows in tiles of (nearly) equal height, at most MR
    let tiles = m.div_ceil(MR);
    let row = |i: usize| i * m / tiles;
    for at in (0..cols).step_by(8 * per) {
        let jp = jp0 + at / 8;
        let w = match file {
            Some(f) => {
                for (i, to) in open.chunks_exact_mut(pb).take((cols - at).div_ceil(8).min(per)).enumerate() {
                    // the last panel's missing outputs: any row, their sums are not stored
                    let rows = core::array::from_fn(|o| &f[((jp + i) * 8 + o).min(q.n - 1) * (k / 2)..][..k / 2]);
                    // SAFETY: AVX2 (asserted).
                    unsafe { unpack(rows, to) };
                }
                open.as_ptr() as *const u8
            }
            // SAFETY: panel jp of the jp1 (asserted).
            None => unsafe { q.w.as_ptr().add(jp * pb) },
        };
        for i in 0..tiles {
            let (r0, r1) = (row(i), row(i + 1));
            // SAFETY: rows r0..r1 of act, panel jp (and the next when `cols` reaches it) of q, their init values and
            // columns of o (asserted above); `kern` was picked for this CPU (`int_x86`).
            unsafe {
                table[r1 - r0 - 1](Tile {
                    q: act.q.as_ptr().add(r0 * k),
                    s: act.s.as_ptr().add(r0 * ng),
                    off: act.off.as_ptr().add(r0 * ng),
                    k,
                    ng,
                    g,
                    w,
                    pb,
                    sw: q.s.as_ptr().add(jp * ng * 8),
                    init: init.as_ptr().add(jp * 8),
                    o: o.add(r0 * stride + at),
                    stride,
                    cols: (cols - at).min(per * 8),
                });
            }
        }
    }
    crate::pool::give_i8(open);
}

// ------------------------------------------------------------------------- int8 weights x 16-bit activations

/// int8 weights with one scale per output (`QuantF`), multiplied by activations rounded to 16 bits: panels of 16
/// outputs, the codes of k and k + 1 side by side, what `vpmaddwd` / `vpdpwssd` multiply with a pair of activations.
/// The integer sums are exact, so the result is the f32 product up to the rounding of the activations (1 / 65534 of the
/// row's largest value at most).
pub(super) struct Pairs {
    n: usize,
    k: usize,
    q: Vec<i8>,
    s: Vec<f32>, // whole panels
}

/// Outputs per panel, and k multiplied before an int32 sum goes over to f32 (256 x 128 x 32767 < 2^31).
const PNR: usize = 16;
const PK: usize = 256;

type PairKern = unsafe fn(*const i16, usize, *const i8, *mut f32);

/// R rows of k codes x P panels at q: the sums of every row into f (R x P * 16).
macro_rules! pair_kernel {
    ($name:ident, $feat:literal, $mac:expr) => {
        #[target_feature(enable = $feat)]
        unsafe fn $name<const R: usize, const P: usize>(a: *const i16, k: usize, q: *const i8, f: *mut f32) {
            // SAFETY: the caller's a (R x k), q (P x k x 16) and f (R x P x 16); k is even.
            unsafe {
                let mut sum = [[[_mm256_setzero_ps(); 2]; P]; R];
                for from in (0..k).step_by(PK) {
                    let mut acc = [[[_mm256_setzero_si256(); 2]; P]; R];
                    for p in (from..(from + PK).min(k)).step_by(2) {
                        for j in 0..P {
                            for h in 0..2 {
                                let w = _mm256_cvtepi8_epi16(_mm_loadu_si128(q.add((j * k + p) * PNR + 16 * h) as *const _));
                                for r in 0..R {
                                    let x = _mm256_castps_si256(_mm256_broadcast_ss(&*(a.add(r * k + p) as *const f32)));
                                    acc[r][j][h] = $mac(acc[r][j][h], w, x);
                                }
                            }
                        }
                    }
                    for (sum, acc) in sum.iter_mut().flatten().flatten().zip(acc.iter().flatten().flatten()) {
                        *sum = _mm256_add_ps(*sum, _mm256_cvtepi32_ps(*acc));
                    }
                }
                for (i, v) in sum.iter().flatten().flatten().enumerate() {
                    _mm256_storeu_ps(f.add(8 * i), *v);
                }
            }
        }
    };
}
pair_kernel!(pairs_avx2, "avx2", |s, w, x| _mm256_add_epi32(s, _mm256_madd_epi16(w, x)));
pair_kernel!(pairs_vnni, "avx2,avxvnni", |s, w, x| _mm256_dpwssd_avx_epi32(s, w, x));
pair_kernel!(pairs_vnni512, "avx2,avx512vl,avx512vnni", |s, w, x| _mm256_dpwssd_epi32(s, w, x));

/// By rows - 1: the kernel and its panels. Few rows take several panels: enough sums in flight for the multiply's latency.
type PairKerns = [(PairKern, usize); 4];

fn pair_kernels(kern: IntX86) -> (PairKerns, PairKern) {
    match kern {
        IntX86::Avx512Vnni => ([(pairs_vnni512::<1, 4>, 4), (pairs_vnni512::<2, 2>, 2), (pairs_vnni512::<3, 1>, 1), (pairs_vnni512::<4, 1>, 1)], pairs_vnni512::<1, 1>),
        IntX86::AvxVnni => ([(pairs_vnni::<1, 4>, 4), (pairs_vnni::<2, 2>, 2), (pairs_vnni::<3, 1>, 1), (pairs_vnni::<4, 1>, 1)], pairs_vnni::<1, 1>),
        _ => ([(pairs_avx2::<1, 4>, 4), (pairs_avx2::<2, 2>, 2), (pairs_avx2::<3, 1>, 1), (pairs_avx2::<4, 1>, 1)], pairs_avx2::<1, 1>),
    }
}

/// Rows of k values as 16-bit codes (rounded half away from zero) and the scale of each row.
pub(super) struct Act16 {
    q: Vec<i16>,
    s: Vec<f32>,
}

impl Act16 {
    pub fn new(a: &[f32], k: usize) -> Act16 {
        let mut q = vec![0i16; a.len()];
        let s = vector(#[inline(always)] || {
            q.chunks_exact_mut(k).zip(a.chunks_exact(k)).map(|(q, x)| {
                let max = absmax(x);
                let inv = if max > 0.0 { 32767.0 / max } else { 0.0 };
                for (q, v) in q.iter_mut().zip(x) {
                    let r = v * inv;
                    *q = (r + 0.5f32.copysign(r)) as i32 as i16;
                }
                max / 32767.0
            }).collect()
        });
        Act16 { q, s }
    }
}

impl Pairs {
    /// Whether this CPU multiplies them (AVX2; without it the f32 product is the faster one). `absmax` wants whole
    /// vectors.
    pub fn fits(k: usize) -> bool {
        k % 16 == 0 && x86() >= X86::Avx2
    }

    pub fn new(n: usize, k: usize, code: impl Fn(usize, usize) -> i8, scale: impl Fn(usize) -> f32) -> Pairs {
        assert!(Pairs::fits(k));
        let np = n.div_ceil(PNR);
        let (mut q, mut s) = (vec![0i8; np * k * PNR], vec![0f32; np * PNR]);
        for j in 0..n {
            let (panel, l) = (&mut q[j / PNR * k * PNR..][..k * PNR], j % PNR);
            for (p, to) in panel.as_chunks_mut::<{ 2 * PNR }>().0.iter_mut().enumerate() {
                (to[2 * l], to[2 * l + 1]) = (code(j, 2 * p), code(j, 2 * p + 1));
            }
            s[j] = scale(j);
        }
        Pairs { n, k, q, s }
    }

    /// Panels.
    pub fn panels(&self) -> usize {
        self.n.div_ceil(PNR)
    }

    /// The outputs of panels jp0..jp1 of every row of `act`, + bias, into out (row r at r * stride).
    #[inline(always)]
    pub fn mul(&self, act: &Act16, bias: Option<&[f32]>, jp0: usize, jp1: usize, out: &mut [f32], stride: usize) {
        let k = self.k;
        let (table, single) = pair_kernels(int_x86());
        let m = act.s.len();
        assert!(jp1 <= self.panels() && act.q.len() == m * k && self.q.len() >= jp1 * k * PNR && x86() >= X86::Avx2);
        for r0 in (0..m).step_by(4) {
            let rows = (m - r0).min(4);
            let mut jp = jp0;
            while jp < jp1 {
                let (kern, np) = if jp + table[rows - 1].1 <= jp1 { table[rows - 1] } else { (single, 1) };
                // a single last panel: a row at a time
                let per = if np < table[rows - 1].1 { 1 } else { rows };
                for r in (r0..r0 + rows).step_by(per) {
                    let mut f = [0f32; 4 * PNR];
                    // SAFETY: `per` rows of k codes from r, np panels from jp (asserted), per x np <= 4 panels of sums;
                    // the kernels are those of this CPU.
                    unsafe { kern(act.q.as_ptr().add(r * k), k, self.q.as_ptr().add(jp * k * PNR), f.as_mut_ptr()) };
                    for (i, f) in f.chunks_exact(np * PNR).take(per).enumerate() {
                        let cols = (np * PNR).min(self.n - jp * PNR);
                        let o = &mut out[(r + i) * stride + (jp - jp0) * PNR..][..cols];
                        let sa = act.s[r + i];
                        for ((o, f), s) in o.iter_mut().zip(f).zip(&self.s[jp * PNR..]) {
                            *o = f * (sa * s);
                        }
                        if let Some(b) = bias {
                            o.iter_mut().zip(&b[jp * PNR..]).for_each(|(o, b)| *o += b);
                        }
                    }
                }
                jp += np;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `Pairs`: every kernel of this CPU the exact integer product of the rounded activations.
    #[test]
    fn pairs_exact() {
        if x86() < X86::Avx2 {
            return;
        }
        let mut seed = 1u32;
        let mut rnd = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            seed >> 16
        };
        for (n, k) in [(1, 16), (37, 64), (130, 512), (64, 624)] {
            let codes: Vec<i8> = (0..n * k).map(|_| rnd() as i8).collect();
            let scale: Vec<f32> = (0..n).map(|_| 0.001 + rnd() as f32 / 1e7).collect();
            let bias: Vec<f32> = (0..n).map(|_| rnd() as f32 / 1e4).collect();
            let w = Pairs::new(n, k, |j, p| codes[j * k + p], |j| scale[j]);
            for m in 1..=6 {
                let a: Vec<f32> = (0..m * k).map(|_| rnd() as f32 / 40000.0 - 0.8).collect();
                let act = Act16::new(&a, k);
                let mut out = vec![0f32; m * n];
                w.mul(&act, Some(&bias), 0, w.panels(), &mut out, n);
                for (i, o) in out.iter().enumerate() {
                    let (r, j) = (i / n, i % n);
                    let part = |from: usize| (from..(from + PK).min(k)).map(|p| act.q[r * k + p] as i32 * codes[j * k + p] as i32).sum::<i32>() as f32;
                    let sum = (0..k).step_by(PK).fold(0f32, |s, from| s + part(from));
                    assert_eq!(*o, sum * (act.s[r] * scale[j]) + bias[j], "{m} x {k} by {n}: {r} {j}");
                    let want = (0..k).map(|p| a[r * k + p] as f64 * codes[j * k + p] as f64).sum::<f64>() * scale[j] as f64 + bias[j] as f64;
                    let most = (0..k).map(|p| (codes[j * k + p] as f64).abs()).sum::<f64>() * act.s[r] as f64 * scale[j] as f64;
                    // half a code of every activation, and the f32 roundings of sums and scales
                    let size = (0..k).map(|p| (a[r * k + p] as f64 * codes[j * k + p] as f64).abs()).sum::<f64>() * scale[j] as f64 + bias[j] as f64;
                    assert!((*o as f64 - want).abs() <= 0.5 * most + 1e-6 * size, "{m} x {k} by {n}: {o} {want}, {most} {size}");
                }
            }
        }
    }

    /// `unpack`: the panels `Quant::rows_with_layout` makes of the same rows.
    #[test]
    fn unpack_same_panels() {
        if x86() < X86::Avx2 {
            return;
        }
        let mut seed = 1u32;
        let mut byte = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 24) as u8
        };
        for k in [16, 48, 64, 192, 400, 1536] {
            let raw: Vec<u8> = (0..8 * k / 2).map(|_| byte()).collect();
            let code = |j: usize, p: usize| (raw[(j * k + p) / 2] >> (p % 2 * 4) & 15) as i8 - 8;
            let q = Quant::rows_with_layout(8, k, 16, true, super::super::Lay::Dot4, |j, r| r.iter_mut().enumerate().for_each(|(p, v)| *v = code(j, p)), |_, _| 1.0);
            let mut got = alloc::vec![0i8; q.w.len()];
            // SAFETY: AVX2 (above).
            unsafe { unpack(core::array::from_fn(|o| &raw[o * k / 2..(o + 1) * k / 2]), &mut got) };
            assert!(got.iter().zip(&q.w).all(|(a, b)| *a as u8 == *b), "k{k}");
        }
    }
}
