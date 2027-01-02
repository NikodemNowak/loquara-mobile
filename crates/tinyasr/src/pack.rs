//! Integer weights from the model file into the panels of the integer kernels (`Quant`), whole words at a time. The same
//! bytes as `Quant::with_layout` makes one weight at a time, which took longer than recognizing a few seconds of speech.

use super::{Lay, Quant};
use alloc::vec;

/// 8 int4 codes as in the file (4 bytes, the low nibble first, offset by 8) -> 4 bytes: byte i holds code i in its low
/// nibble and code i + 4 in its high one, two's complement.
#[inline(always)]
fn nibbles8(b: [u8; 4]) -> [u8; 4] {
    let w = u32::from_le_bytes(b) ^ 0x8888_8888; // offset 8 -> two's complement
    let (even, odd) = (w & 0x0f0f_0f0f, (w >> 4) & 0x0f0f_0f0f); // codes 0, 2, 4, 6 and 1, 3, 5, 7
    let pair = |v: u32| (v | (v >> 12)) & 0xffff; // codes (0, 4) and (2, 6) each in a byte
    let apart = |v: u32| (v | (v << 8)) & 0x00ff_00ff;
    (apart(pair(even)) | (apart(pair(odd)) << 8)).to_le_bytes()
}

/// 16 int4 codes as in the file -> 8 bytes: byte i holds code i in its low nibble and code i + 8 in its high one.
#[inline(always)]
fn nibbles16(b: [u8; 8]) -> [u8; 8] {
    let w = u64::from_le_bytes(b) ^ 0x8888_8888_8888_8888;
    let (even, odd) = (w & 0x0f0f_0f0f_0f0f_0f0f, (w >> 4) & 0x0f0f_0f0f_0f0f_0f0f);
    let pair = |v: u64| (v | (v >> 28)) & 0xffff_ffff;
    let apart = |v: u64| {
        let v = (v | (v << 16)) & 0x0000_ffff_0000_ffff;
        (v | (v << 8)) & 0x00ff_00ff_00ff_00ff
    };
    (apart(pair(even)) | (apart(pair(odd)) << 8)).to_le_bytes()
}

/// One output's codes (`src`, N bytes a step) into its lane of a panel: bytes `lane .. lane + N` of every `step`.
#[inline(always)]
fn lane<const N: usize>(dst: &mut [u8], step: usize, lane: usize, src: &[u8], f: impl Fn([u8; N]) -> [u8; N]) {
    for (d, s) in dst.chunks_exact_mut(step).zip(src.chunks_exact(N)) {
        d[lane..lane + N].copy_from_slice(&f(s.try_into().unwrap()));
    }
}

impl Quant {
    /// `Quant::new` from the codes as the file has them, n rows of k (`raw`: int8, or int4 offset by 8, two per byte, the
    /// low nibble first), and their scales (n x k / group).
    pub fn from_file(n: usize, k: usize, group: usize, int4: bool, raw: &[u8], scale: &[f32]) -> Quant {
        Quant::from_file_as(n, k, group, int4, super::layout(), raw, scale)
    }

    pub fn from_file_as(n: usize, k: usize, group: usize, int4: bool, lay: Lay, raw: &[u8], scale: &[f32]) -> Quant {
        assert!(n > 0 && group > 0 && group % 16 == 0 && k % group == 0);
        const WD: usize = 8; // outputs per panel, in both layouts
        let row = if int4 { k / 2 } else { k };
        let (ng, np, pb) = (k / group, n.div_ceil(WD), row * WD);
        assert!(lay.width() == WD && raw.len() >= n * row && scale.len() >= n * ng);
        let mut w = vec![0u8; np * pb];
        let mut s = vec![0f32; np * ng * WD];
        let by = if int4 { 1.0 / 16.0 } else { 1.0 }; // exact
        for j in 0..n {
            let (jp, o) = (j / WD, j % WD);
            let (panel, src) = (&mut w[jp * pb..(jp + 1) * pb], &raw[j * row..(j + 1) * row]);
            match (lay, int4) {
                (Lay::Dot4, true) => lane(panel, 32, 4 * o, src, nibbles8),
                (Lay::Dot4, false) => lane::<4>(panel, 32, 4 * o, src, |b| b),
                (Lay::Pair, true) => lane(panel, 64, 8 * o, src, nibbles16),
                (Lay::Pair, false) => lane::<8>(panel, 64, 8 * o, src, |b| b),
            }
            for (c, v) in scale[j * ng..(j + 1) * ng].iter().enumerate() {
                s[(jp * ng + c) * WD + o] = v * by;
            }
        }
        Quant {
            n,
            k,
            group,
            int4,
            lay,
            w: crate::kernels::Lines::new(w),
            #[cfg(all(feature = "std", target_arch = "x86_64", any(windows, unix)))]
            file: None,
            s,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_as_one_weight_at_a_time() {
        let mut seed = 7u32;
        let mut rnd = move || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            seed >> 16
        };
        for (n, k, group) in [(1, 16, 16), (7, 64, 32), (8, 96, 96), (21, 192, 64), (40, 32, 16)] {
            for int4 in [true, false] {
                let row = if int4 { k / 2 } else { k };
                let raw: Vec<u8> = (0..n * row).map(|_| rnd() as u8).collect();
                let scale: Vec<f32> = (0..n * k / group).map(|_| rnd() as f32 / 9e4).collect();
                let code = |j: usize, kk: usize| {
                    let i = j * k + kk;
                    if int4 { (raw[i / 2] >> (i % 2 * 4) & 15) as i8 - 8 } else { raw[i] as i8 }
                };
                for lay in [Lay::Dot4, Lay::Pair] {
                    let a = Quant::from_file_as(n, k, group, int4, lay, &raw, &scale);
                    let b = Quant::with_layout(n, k, group, int4, lay, code, |j, c| scale[j * (k / group) + c]);
                    assert!(a.w[..] == b.w[..] && a.s == b.s, "{n} x {k}, groups of {group}, int4 {int4}, {lay:?}");
                }
            }
        }
    }
}
