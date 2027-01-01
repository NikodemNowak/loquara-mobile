//! Activations on x86-64 written with AVX2 instructions where LLVM's vectorized loop does needless work. Each does the
//! operations of the plain code (`kernels::exp`, `kernels::ln`) that matter for its range, in the same order and
//! without fused multiply-adds: the same bits (`kernels::tests::x86_swoosh_same_bits`).

use super::{X86, x86};
use core::arch::x86_64::*;

/// softplus(v - shift) - 0.08 v - c for whole vectors at the start of x; how many values it did.
pub fn swoosh(x: &mut [f32], shift: f32, c: f32) -> usize {
    // AVX-512: LLVM's loop has twice the width
    if x86() != X86::Avx2 {
        return 0;
    }
    let (v, _) = x.as_chunks_mut::<8>();
    let n = v.len() * 8;
    // SAFETY: AVX2 was detected on this CPU.
    unsafe { swoosh_avx2(v, shift, c) };
    n
}

/// Against `exp` and `ln` for any value: floor is one instruction, exp's argument is never positive (only the lower
/// clamp), and ln's is in (1, 2], so its exponent is 0 or 1: a compare with sqrt 2.
#[target_feature(enable = "avx2")]
#[allow(clippy::approx_constant)] // polynomial coefficients
fn swoosh_avx2(x: &mut [[f32; 8]], shift: f32, c: f32) {
    let f = |v: f32| _mm256_set1_ps(v);
    let (one, sign) = (f(1.0), f(-0.0));
    macro_rules! horner {
        ($x:expr, $first:expr $(, $k:expr)*) => {{
            let p = f($first);
            $(let p = _mm256_add_ps(f($k), _mm256_mul_ps($x, p));)*
            p
        }};
    }
    for v in x {
        // SAFETY: 8 values.
        let v0 = unsafe { _mm256_loadu_ps(v.as_ptr()) };
        let y = _mm256_sub_ps(v0, f(shift));
        // e = exp(-|y|); max keeps a NaN in its second operand
        let t = _mm256_max_ps(f(-126.0), _mm256_mul_ps(_mm256_or_ps(y, sign), f(core::f32::consts::LOG2_E)));
        let i = _mm256_floor_ps(t);
        let p = horner!(_mm256_sub_ps(t, i), 0.001_333_355, 0.009_618_129, 0.055_504_11, 0.240_226_5, 0.693_147_2, 1.0);
        // 2^i: i + 127 is in the low bits of i + 127 + 2^23, the shift drops the rest
        let i = _mm256_add_ps(_mm256_add_ps(i, f(127.0)), f(8_388_608.0));
        let e = _mm256_mul_ps(_mm256_castsi256_ps(_mm256_slli_epi32::<23>(_mm256_castps_si256(i))), p);
        // ln(1 + e): halved from sqrt 2 on
        let u = _mm256_add_ps(one, e);
        let big = _mm256_cmp_ps::<_CMP_GE_OQ>(u, f(f32::from_bits(0x3fb5_04f3)));
        let half = _mm256_and_si256(_mm256_castps_si256(big), _mm256_set1_epi32(1 << 23));
        let m = _mm256_castsi256_ps(_mm256_sub_epi32(_mm256_castps_si256(u), half));
        let s = _mm256_div_ps(_mm256_sub_ps(m, one), _mm256_add_ps(m, one));
        let p = horner!(_mm256_mul_ps(s, s), 0.181_818_2, 0.222_222_2, 0.285_714_3, 0.4, 0.666_666_7, 2.0);
        let l = _mm256_add_ps(_mm256_and_ps(big, f(core::f32::consts::LN_2)), _mm256_mul_ps(s, p));
        let sp = _mm256_add_ps(_mm256_max_ps(y, f(0.0)), l);
        let o = _mm256_sub_ps(_mm256_sub_ps(sp, _mm256_mul_ps(f(0.08), v0)), f(c));
        // SAFETY: as above.
        unsafe { _mm256_storeu_ps(v.as_mut_ptr(), o) };
    }
}
