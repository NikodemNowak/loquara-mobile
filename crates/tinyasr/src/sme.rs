//! `Quant` in the `sdot` layout on SME2 (Apple M4 and A18 on, some 2026 Android phones): the outer products of 4 k of 16
//! activation rows and 16 outputs in one instruction, on the matrix unit. The integer sums are exact and the scales go
//! through the same fused multiply-adds as in `neon::dot4`: the same bits.
//!
//! On after `crate::choose_kernel` has found it right and clearly faster in this process (the cores of a cluster share one
//! matrix unit, so what it gains depends on the chip and the threads), or on request (TINYASR_KERNEL=sme2).
//!
//! The processor is in streaming mode, and ZA in use, only inside the one block of assembly in `run`: it calls nothing,
//! has one way out, and leaves nothing behind there. The system saves both with the thread's other registers when it
//! interrupts, moves or suspends the thread.
//!
//! The matrix register ZA (64-byte vectors: 4 tiles of 16 x 16 values, vector 4 r + t is row r of tile t) holds two
//! blocks of 16 x 16 results at a time: tiles 0 and 1 sum integers, tiles 2 and 3 the scaled results. Two blocks are 32
//! rows x 16 outputs, or 16 rows x 32 outputs.

use super::Quant;
use alloc::vec::Vec;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

/// Whether this CPU has SME2 with 64-byte vectors, and the system lets programs use it. Asks the system only: where SME is
/// there but switched off (iOS on A18 and later; some virtual machines) its instructions, RDSVL too, end the program.
#[allow(unsafe_code)]
pub fn usable() -> bool {
    static U: OnceLock<bool> = OnceLock::new();
    *U.get_or_init(|| {
        #[cfg(target_vendor = "apple")]
        let has = {
            // the vector length is 0 on iPhones, whose system keeps SME from programs though FEAT_SME2 is 1
            ask(c"hw.optional.arm.FEAT_SME2") == Some(1) && ask(c"hw.optional.arm.sme_max_svl_b") == Some(64)
        };
        #[cfg(any(target_os = "linux", target_os = "android"))]
        let has = {
            unsafe extern "C" {
                fn getauxval(t: core::ffi::c_ulong) -> core::ffi::c_ulong;
                fn prctl(option: core::ffi::c_int, ...) -> core::ffi::c_int;
            }
            const HWCAP2: u64 = 1 << 23 | 1 << 37; // SME, SME2
            // SAFETY: getauxval only reads the auxiliary vector (AT_HWCAP2); PR_SME_GET_VL takes no arguments and returns
            // this thread's streaming vector length in bytes (the low 16 bits), or -1.
            unsafe { getauxval(26) & HWCAP2 == HWCAP2 && matches!(prctl(64), vl if vl >= 0 && vl & 0xffff == 64) }
        };
        #[cfg(not(any(target_vendor = "apple", target_os = "linux", target_os = "android")))]
        let has = false;
        has
    })
}

/// Whether to multiply on it.
static ON: AtomicBool = AtomicBool::new(false);

/// Whether to multiply on it: chosen (`turn_on`), or asked for and usable.
pub fn on() -> bool {
    static ASKED: OnceLock<bool> = OnceLock::new();
    ON.load(Ordering::Relaxed) || *ASKED.get_or_init(|| super::path() == super::Path::Dot && std::env::var("TINYASR_KERNEL").is_ok_and(|v| v == "sme2") && usable())
}

/// From now on. The caller has checked `usable`, that the layout is that of `Path::Dot`, and the results.
pub fn turn_on() {
    ON.store(true, Ordering::Relaxed);
}

/// What the system says, for a report.
pub fn system() -> alloc::string::String {
    #[cfg(target_vendor = "apple")]
    {
        let n = |name| ask(name).map_or("?".into(), |v| alloc::format!("{v}"));
        alloc::format!(
            "dotprod {}, i8mm {}, sme2 {}, vector {} bytes, {} fast cores",
            n(c"hw.optional.arm.FEAT_DotProd"),
            n(c"hw.optional.arm.FEAT_I8MM"),
            n(c"hw.optional.arm.FEAT_SME2"),
            n(c"hw.optional.arm.sme_max_svl_b"),
            n(c"hw.perflevel0.logicalcpu")
        )
    }
    #[cfg(not(target_vendor = "apple"))]
    {
        let has = |b: bool| u8::from(b);
        alloc::format!("dotprod {}, i8mm {}, sme2 {}", has(std::arch::is_aarch64_feature_detected!("dotprod")), has(std::arch::is_aarch64_feature_detected!("i8mm")), has(usable()))
    }
}

/// A number from sysctl; None: no such name.
#[cfg(target_vendor = "apple")]
#[allow(unsafe_code)]
fn ask(name: &core::ffi::CStr) -> Option<u64> {
    unsafe extern "C" {
        fn sysctlbyname(name: *const core::ffi::c_char, old: *mut core::ffi::c_void, oldlen: *mut usize, new: *const core::ffi::c_void, newlen: usize) -> i32;
    }
    // 4 or 8 bytes, little-endian
    let mut v = 0u64;
    let mut n = size_of::<u64>();
    // SAFETY: v holds n bytes; sysctlbyname writes at most n.
    let r = unsafe { sysctlbyname(name.as_ptr(), (&raw mut v).cast(), &mut n, core::ptr::null(), 0) };
    (r == 0).then_some(v)
}

/// Whether ZA is free: not in use by this thread, nor holding what a caller (some other library's SME code) still
/// expects to find there (the procedure call standard's lazy saving: TPIDR2_EL0 is then not 0).
#[allow(unsafe_code)]
fn free() -> bool {
    let (svcr, tpidr2): (u64, u64);
    // SAFETY: called when `usable`: both registers (SVCR, TPIDR2_EL0) can be read.
    unsafe { core::arch::asm!("mrs {}, S3_3_C4_C2_2", "mrs {}, S3_3_C13_C0_5", out(reg) svcr, out(reg) tpidr2, options(nomem, nostack)) };
    svcr & 3 == 0 && tpidr2 == 0
}

/// Two blocks of 16 x 16 results: block i is activations `a[i]` x outputs `w[i]`. A panel of the layout has 8 outputs, so
/// every 16 outputs come from two, the second one's addresses 32 bytes early (it is loaded into the upper half of a vector).
#[repr(C)]
struct Two {
    a: [*const i8; 2],    // 16 rows: for every 4 k, 16 x 4 codes
    x: [*const f32; 2],   // their scales: for every group, 16
    w: [[*const u8; 2]; 2],
    s: [[*const f32; 2]; 2], // the outputs' scales: for every group, 8 in each
    bias: [*const f32; 2],
    out: [*mut f32; 2],
}

/// Rows of `q` (k codes each, a multiple of 16 rows) as `Two::a`, and of `sa` as `Two::x`.
#[allow(unsafe_code)]
fn interleave(q: &[i8], sa: &[f32], k: usize, ng: usize) -> (Vec<i8>, Vec<f32>) {
    use core::arch::aarch64::*;
    let (mut a, mut x) = (crate::pool::any_i8(q.len()), crate::pool::any(sa.len()));
    assert!(k % 16 == 0 && q.len() % (16 * k) == 0 && sa.len() == q.len() / k * ng);
    for (a, q) in a.chunks_exact_mut(16 * k).zip(q.chunks_exact(16 * k)) {
        for (r, q) in q.chunks_exact(4 * k).enumerate() {
            for p in (0..k).step_by(16) {
                // SAFETY: q holds 4 rows of k codes and a 16 k, p + 16 <= k: 16 codes of each row, and the 4 places of
                // these 4 rows in the steps p / 4 .. p / 4 + 4 (64 bytes each).
                unsafe {
                    let row = |i: usize| vreinterpretq_s32_s8(vld1q_s8(q.as_ptr().add(i * k + p)));
                    let (r0, r1, r2, r3) = (row(0), row(1), row(2), row(3));
                    let (a0, a1) = (vreinterpretq_s64_s32(vtrn1q_s32(r0, r1)), vreinterpretq_s64_s32(vtrn1q_s32(r2, r3)));
                    let (b0, b1) = (vreinterpretq_s64_s32(vtrn2q_s32(r0, r1)), vreinterpretq_s64_s32(vtrn2q_s32(r2, r3)));
                    let to = a.as_mut_ptr().add(16 * p + 16 * r);
                    for (i, v) in [vtrn1q_s64(a0, a1), vtrn1q_s64(b0, b1), vtrn2q_s64(a0, a1), vtrn2q_s64(b0, b1)].into_iter().enumerate() {
                        vst1q_s8(to.add(64 * i), vreinterpretq_s8_s64(v));
                    }
                }
            }
        }
    }
    for (x, sa) in x.chunks_exact_mut(16 * ng).zip(sa.chunks_exact(16 * ng)) {
        for (r, sa) in sa.chunks_exact(ng).enumerate() {
            for (c, v) in sa.iter().enumerate() {
                x[c * 16 + r] = *v;
            }
        }
    }
    (a, x)
}

/// `Quant::block4` for as many rows and panels as fit; the others go to the plain kernel. False: ZA is taken, nothing done.
#[allow(unsafe_code, clippy::too_many_arguments)]
pub fn block4(m: &Quant, q: &[i8], sa: &[f32], rows: usize, jp0: usize, jp1: usize, bias: &[f32], out: &mut [f32], c0: usize, stride: usize) -> bool {
    let (k, g) = (m.k, m.group);
    let (ng, pb) = (k / g, m.panel_bytes());
    if rows < 16 || !free() {
        return false;
    }
    let r16 = rows / 16 * 16;
    let whole = jp1.min(m.n / 8); // panels of 8 outputs
    assert!(jp0 <= jp1 && k % g == 0 && g % 16 == 0 && q.len() >= rows * k && sa.len() >= rows * ng);
    assert!(m.w.len() >= whole * pb && m.s.len() >= whole * ng * 8 && bias.len() >= whole * 8);
    assert!(whole <= jp0 || (jp0 * 8 >= c0 && (rows - 1) * stride + whole * 8 - c0 <= out.len()));
    let (a, x) = interleave(&q[..r16 * k], &sa[..r16 * ng], k, ng);
    let op = out.as_mut_ptr();
    // 16 rows from r on, 16 outputs from panel jp on
    let block = |r: usize, jp: usize| {
        debug_assert!(r + 16 <= r16 && jp + 2 <= whole);
        // SAFETY: inside a, x, m.w, m.s, bias and out (asserted above); the addresses 32 bytes early are not read as such
        // (`wrapping_sub`).
        unsafe {
            (
                a.as_ptr().add(r * k),
                x.as_ptr().add(r * ng),
                [m.w.as_ptr().add(jp * pb), m.w.as_ptr().add((jp + 1) * pb).wrapping_sub(32)],
                [m.s.as_ptr().add(jp * ng * 8), m.s.as_ptr().add((jp + 1) * ng * 8).wrapping_sub(8)],
                bias.as_ptr().add(jp * 8),
                op.add(r * stride + jp * 8 - c0),
            )
        }
    };
    let two = |(r, jp): (usize, usize), (r2, jp2): (usize, usize)| {
        let (b, c) = (block(r, jp), block(r2, jp2));
        Two { a: [b.0, c.0], x: [b.1, c.1], w: [b.2, c.2], s: [b.3, c.3], bias: [b.4, c.4], out: [b.5, c.5] }
    };
    let r32 = rows / 32 * 32;
    let (mut tall, mut wide) = (Vec::new(), Vec::new()); // 32 rows x 16 outputs; 16 rows x 32 outputs
    let mut end = [jp0; 2]; // the first panel not in them
    for r in (0..r32).step_by(32) {
        end[0] = jp0;
        while end[0] + 2 <= whole {
            tall.push(two((r, end[0]), (r + 16, end[0])));
            end[0] += 2;
        }
    }
    if r16 > r32 {
        while end[1] + 4 <= whole {
            wide.push(two((r32, end[1]), (r32, end[1] + 2)));
            end[1] += 4;
        }
    }
    // SAFETY: SME2 with 64-byte vectors (`on`), ZA is free; every block lies inside its slices (`block`), whose results
    // no other holds.
    unsafe {
        match m.int4 {
            true => {
                run::<true, false>(&tall, ng, g, stride);
                run::<true, true>(&wide, ng, g, stride);
            }
            false => {
                run::<false, false>(&tall, ng, g, stride);
                run::<false, true>(&wide, ng, g, stride);
            }
        }
    }
    crate::pool::give_i8(a);
    crate::pool::give(x);
    // the rest: narrow or odd panels of these rows, then the last rows
    for (r0, r1, jp) in [(0, r32, end[0]), (r32, r16, end[1]), (r16, rows, jp0)] {
        if r0 < r1 && jp < jp1 {
            m.block4_neon(&q[r0 * k..], &sa[r0 * ng..], r1 - r0, jp, jp1, bias, &mut out[r0 * stride..], c0, stride);
        }
    }
    true
}

/// Computes the blocks of `all`, all with the same shape: 32 rows x 16 outputs (w[0] = w[1]), or `WIDE` 16 rows x 32
/// outputs (a[0] = a[1]).
///
/// Safety: SME2 with 64-byte vectors, ZA free; the addresses as `Two` says, for ng groups of g (a multiple of 16) and 16
/// rows of results `stride` apart.
#[allow(unsafe_code)]
unsafe fn run<const INT4: bool, const WIDE: bool>(all: &[Two], ng: usize, g: usize, stride: usize) {
    if all.is_empty() || ng == 0 {
        return;
    }
    // Registers: x0 the current `Two`; x1, x2 a; x3, x4 and x5, x6 w; x7, x17 x; x13, x14 and x15, x16 s; w8 = 0 and
    // w9 = 8 pick vectors of ZA; x10 groups, x11 steps of 16 k left; x12 = 32, then the row to store.
    // p0 and pn8 (for several registers) all, p1 the lower and p2 the upper 32 bytes.
    macro_rules! go {
        ($($step:expr),+) => {
            // SAFETY: the caller's. Streaming mode clears every vector and predicate register on the way in and out: all
            // are given up here; it ends before the block does, with ZA off.
            unsafe {
                core::arch::asm!(
                    ".arch_extension sme2",
                    "smstart",
                    "ptrue p0.b",
                    "ptrue p1.b, vl32",
                    "not p2.b, p0/z, p1.b",
                    "ptrue pn8.b",
                    "mov w8, #0",
                    "mov w9, #8",
                    "2:",
                    "ldp x1, x2, [x0]",
                    "ldp x7, x17, [x0, #16]",
                    "ldp x3, x4, [x0, #32]",
                    "ldp x5, x6, [x0, #48]",
                    "ldp x13, x14, [x0, #64]",
                    "ldp x15, x16, [x0, #80]",
                    "mov x10, {ng}",
                    "zero {{za}}",
                    // one group: the integer sums
                    "3:",
                    "mov x11, {steps}",
                    "mov x12, #32",
                    "4:",
                    $($step,)+
                    "subs x11, x11, #1",
                    "b.ne 4b",
                    // the scales of the outputs (z12, z13) and of the rows (z14, z15)
                    "ld1w {{z12.s}}, p1/z, [x13]",
                    "ld1w {{z8.s}}, p2/z, [x14]",
                    "ld1w {{z13.s}}, p1/z, [x15]",
                    "ld1w {{z9.s}}, p2/z, [x16]",
                    "orr z12.d, z12.d, z8.d",
                    "orr z13.d, z13.d, z9.d",
                    "add x13, x13, #32",
                    "add x14, x14, #32",
                    "add x15, x15, #32",
                    "add x16, x16, #32",
                    "ld1w {{z14.s}}, p0/z, [x7]",
                    "ld1w {{z15.s}}, p0/z, [x17]",
                    "add x7, x7, #64",
                    "add x17, x17, #64",
                    // each tile: the sums as floats (4 rows a register group) in z16-z31, its place taken by the
                    // products of the scales (rounded once, as `vmulq_n_f32` does), then results += sums * products
                    "mova {{z16.d-z19.d}}, za.d[w8, 0, vgx4]",
                    "mova {{z20.d-z23.d}}, za.d[w8, 4, vgx4]",
                    "mova {{z24.d-z27.d}}, za.d[w9, 0, vgx4]",
                    "mova {{z28.d-z31.d}}, za.d[w9, 4, vgx4]",
                    "scvtf {{z16.s-z19.s}}, {{z16.s-z19.s}}",
                    "scvtf {{z20.s-z23.s}}, {{z20.s-z23.s}}",
                    "scvtf {{z24.s-z27.s}}, {{z24.s-z27.s}}",
                    "scvtf {{z28.s-z31.s}}, {{z28.s-z31.s}}",
                    "zero {{za0.s}}",
                    "fmopa za0.s, p0/m, p0/m, z14.s, z12.s",
                    "mova {{z0.d-z3.d}}, za.d[w8, 0, vgx4]",
                    "mova {{z4.d-z7.d}}, za.d[w8, 4, vgx4]",
                    "fmla za.s[w8, 2, vgx4], {{z16.s-z19.s}}, {{z0.s-z3.s}}",
                    "fmla za.s[w8, 6, vgx4], {{z20.s-z23.s}}, {{z4.s-z7.s}}",
                    "mova {{z0.d-z3.d}}, za.d[w9, 0, vgx4]",
                    "mova {{z4.d-z7.d}}, za.d[w9, 4, vgx4]",
                    "fmla za.s[w9, 2, vgx4], {{z24.s-z27.s}}, {{z0.s-z3.s}}",
                    "fmla za.s[w9, 6, vgx4], {{z28.s-z31.s}}, {{z4.s-z7.s}}",
                    "mova {{z16.d-z19.d}}, za.d[w8, 1, vgx4]",
                    "mova {{z20.d-z23.d}}, za.d[w8, 5, vgx4]",
                    "mova {{z24.d-z27.d}}, za.d[w9, 1, vgx4]",
                    "mova {{z28.d-z31.d}}, za.d[w9, 5, vgx4]",
                    "scvtf {{z16.s-z19.s}}, {{z16.s-z19.s}}",
                    "scvtf {{z20.s-z23.s}}, {{z20.s-z23.s}}",
                    "scvtf {{z24.s-z27.s}}, {{z24.s-z27.s}}",
                    "scvtf {{z28.s-z31.s}}, {{z28.s-z31.s}}",
                    "zero {{za1.s}}",
                    "fmopa za1.s, p0/m, p0/m, z15.s, z13.s",
                    "mova {{z0.d-z3.d}}, za.d[w8, 1, vgx4]",
                    "mova {{z4.d-z7.d}}, za.d[w8, 5, vgx4]",
                    "fmla za.s[w8, 3, vgx4], {{z16.s-z19.s}}, {{z0.s-z3.s}}",
                    "fmla za.s[w8, 7, vgx4], {{z20.s-z23.s}}, {{z4.s-z7.s}}",
                    "mova {{z0.d-z3.d}}, za.d[w9, 1, vgx4]",
                    "mova {{z4.d-z7.d}}, za.d[w9, 5, vgx4]",
                    "fmla za.s[w9, 3, vgx4], {{z24.s-z27.s}}, {{z0.s-z3.s}}",
                    "fmla za.s[w9, 7, vgx4], {{z28.s-z31.s}}, {{z4.s-z7.s}}",
                    "zero {{za0.s, za1.s}}",
                    "subs x10, x10, #1",
                    "b.ne 3b",
                    // + bias, row by row into out
                    "ldp x1, x2, [x0, #96]",
                    "ldp x3, x4, [x0, #112]",
                    "ld1w {{z0.s}}, p0/z, [x1]",
                    "ld1w {{z4.s}}, p0/z, [x2]",
                    "mov w12, #0",
                    "5:",
                    "mova z1.s, p0/m, za2h.s[w12, 0]",
                    "mova z5.s, p0/m, za3h.s[w12, 0]",
                    "fadd z1.s, z1.s, z0.s",
                    "fadd z5.s, z5.s, z4.s",
                    "st1w {{z1.s}}, p0, [x3]",
                    "st1w {{z5.s}}, p0, [x4]",
                    "add x3, x3, {stride}, lsl #2",
                    "add x4, x4, {stride}, lsl #2",
                    "add w12, w12, #1",
                    "cmp w12, #16",
                    "b.ne 5b",
                    "add x0, x0, #128",
                    "cmp x0, {end}",
                    "b.ne 2b",
                    "smstop",
                    ng = in(reg) ng,
                    steps = in(reg) g / 16,
                    stride = in(reg) stride,
                    end = in(reg) all.as_ptr_range().end,
                    inout("x0") all.as_ptr() => _,
                    out("x1") _, out("x2") _, out("x3") _, out("x4") _, out("x5") _, out("x6") _, out("x7") _, out("x8") _,
                    out("x9") _, out("x10") _, out("x11") _, out("x12") _, out("x13") _, out("x14") _, out("x15") _,
                    out("x16") _, out("x17") _,
                    out("v0") _, out("v1") _, out("v2") _, out("v3") _, out("v4") _, out("v5") _, out("v6") _, out("v7") _,
                    out("v8") _, out("v9") _, out("v10") _, out("v11") _, out("v12") _, out("v13") _, out("v14") _, out("v15") _,
                    out("v16") _, out("v17") _, out("v18") _, out("v19") _, out("v20") _, out("v21") _, out("v22") _, out("v23") _,
                    out("v24") _, out("v25") _, out("v26") _, out("v27") _, out("v28") _, out("v29") _, out("v30") _, out("v31") _,
                    out("p0") _, out("p1") _, out("p2") _, out("p3") _, out("p4") _, out("p5") _, out("p6") _, out("p7") _,
                    out("p8") _, out("p9") _, out("p10") _, out("p11") _, out("p12") _, out("p13") _, out("p14") _, out("p15") _,
                    out("ffr") _,
                    options(nostack),
                )
            }
        };
    }
    const { assert!(size_of::<Two>() == 128) };
    // 16 k. The weights of 16 outputs: 32 bytes from each panel, for 8 k (int4: the low nibbles the first 4 k, the high
    // ones the next, times 16) or for 4 k (int8).
    macro_rules! load {
        ($z:literal, $t:literal, $lo:literal, $hi:literal, $at:literal) => {
            concat!(
                "ld1b {{z", $z, ".b}}, p1/z, [", $lo, $at, "]\n",
                "ld1b {{z", $t, ".b}}, p2/z, [", $hi, $at, "]\n",
                "orr z", $z, ".d, z", $z, ".d, z", $t, ".d"
            )
        };
    }
    macro_rules! nibbles {
        ($z:literal, $hi:literal) => {
            concat!("movprfx z", $hi, ", z", $z, "\nand z", $hi, ".b, z", $hi, ".b, #0xf0\nlsl z", $z, ".b, z", $z, ".b, #4")
        };
    }
    match (INT4, WIDE) {
        (true, false) => go!(
            "ld1b {{z0.b-z3.b}}, pn8/z, [x1]",
            "ld1b {{z4.b-z7.b}}, pn8/z, [x2]",
            load!("16", "20", "x3", "x4", ""),
            load!("18", "21", "x3", "x4", ", x12"),
            nibbles!("16", "17"),
            nibbles!("18", "19"),
            "smopa za0.s, p0/m, p0/m, z0.b, z16.b",
            "smopa za1.s, p0/m, p0/m, z4.b, z16.b",
            "smopa za0.s, p0/m, p0/m, z1.b, z17.b",
            "smopa za1.s, p0/m, p0/m, z5.b, z17.b",
            "smopa za0.s, p0/m, p0/m, z2.b, z18.b",
            "smopa za1.s, p0/m, p0/m, z6.b, z18.b",
            "smopa za0.s, p0/m, p0/m, z3.b, z19.b",
            "smopa za1.s, p0/m, p0/m, z7.b, z19.b",
            "add x1, x1, #256",
            "add x2, x2, #256",
            "add x3, x3, #64",
            "add x4, x4, #64"
        ),
        (true, true) => go!(
            "ld1b {{z0.b-z3.b}}, pn8/z, [x1]",
            load!("16", "20", "x3", "x4", ""),
            load!("18", "21", "x3", "x4", ", x12"),
            load!("24", "22", "x5", "x6", ""),
            load!("26", "23", "x5", "x6", ", x12"),
            nibbles!("16", "17"),
            nibbles!("18", "19"),
            nibbles!("24", "25"),
            nibbles!("26", "27"),
            "smopa za0.s, p0/m, p0/m, z0.b, z16.b",
            "smopa za1.s, p0/m, p0/m, z0.b, z24.b",
            "smopa za0.s, p0/m, p0/m, z1.b, z17.b",
            "smopa za1.s, p0/m, p0/m, z1.b, z25.b",
            "smopa za0.s, p0/m, p0/m, z2.b, z18.b",
            "smopa za1.s, p0/m, p0/m, z2.b, z26.b",
            "smopa za0.s, p0/m, p0/m, z3.b, z19.b",
            "smopa za1.s, p0/m, p0/m, z3.b, z27.b",
            "add x1, x1, #256",
            "add x3, x3, #64",
            "add x4, x4, #64",
            "add x5, x5, #64",
            "add x6, x6, #64"
        ),
        (false, false) => go!(
            "ld1b {{z0.b-z3.b}}, pn8/z, [x1]",
            "ld1b {{z4.b-z7.b}}, pn8/z, [x2]",
            load!("16", "20", "x3", "x4", ""),
            load!("17", "21", "x3", "x4", ", x12"),
            "add x3, x3, #64",
            "add x4, x4, #64",
            load!("18", "20", "x3", "x4", ""),
            load!("19", "21", "x3", "x4", ", x12"),
            "smopa za0.s, p0/m, p0/m, z0.b, z16.b",
            "smopa za1.s, p0/m, p0/m, z4.b, z16.b",
            "smopa za0.s, p0/m, p0/m, z1.b, z17.b",
            "smopa za1.s, p0/m, p0/m, z5.b, z17.b",
            "smopa za0.s, p0/m, p0/m, z2.b, z18.b",
            "smopa za1.s, p0/m, p0/m, z6.b, z18.b",
            "smopa za0.s, p0/m, p0/m, z3.b, z19.b",
            "smopa za1.s, p0/m, p0/m, z7.b, z19.b",
            "add x1, x1, #256",
            "add x2, x2, #256",
            "add x3, x3, #64",
            "add x4, x4, #64"
        ),
        (false, true) => go!(
            "ld1b {{z0.b-z3.b}}, pn8/z, [x1]",
            load!("16", "20", "x3", "x4", ""),
            load!("17", "21", "x3", "x4", ", x12"),
            load!("24", "22", "x5", "x6", ""),
            load!("25", "23", "x5", "x6", ", x12"),
            "add x3, x3, #64",
            "add x4, x4, #64",
            "add x5, x5, #64",
            "add x6, x6, #64",
            load!("18", "20", "x3", "x4", ""),
            load!("19", "21", "x3", "x4", ", x12"),
            load!("26", "22", "x5", "x6", ""),
            load!("27", "23", "x5", "x6", ", x12"),
            "smopa za0.s, p0/m, p0/m, z0.b, z16.b",
            "smopa za1.s, p0/m, p0/m, z0.b, z24.b",
            "smopa za0.s, p0/m, p0/m, z1.b, z17.b",
            "smopa za1.s, p0/m, p0/m, z1.b, z25.b",
            "smopa za0.s, p0/m, p0/m, z2.b, z18.b",
            "smopa za1.s, p0/m, p0/m, z2.b, z26.b",
            "smopa za0.s, p0/m, p0/m, z3.b, z19.b",
            "smopa za1.s, p0/m, p0/m, z3.b, z27.b",
            "add x1, x1, #256",
            "add x3, x3, #64",
            "add x4, x4, #64",
            "add x5, x5, #64",
            "add x6, x6, #64"
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kernels::Lay;

    #[test]
    fn same_bits_as_neon() {
        if !usable() {
            std::println!("no SME2 with 64-byte vectors here: nothing tested");
            return;
        }
        let mut seed = 11u32;
        let mut rnd = move || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) as i32
        };
        for (n, k, g) in [(16, 16, 16), (24, 64, 64), (8, 64, 32), (32, 128, 64), (61, 192, 64), (129, 384, 64), (50, 128, 128)] {
            for int4 in [true, false] {
                let row = if int4 { k / 2 } else { k };
                let raw: Vec<u8> = (0..n * row).map(|_| rnd() as u8).collect();
                let scale: Vec<f32> = (0..n * k / g).map(|_| rnd() as f32 / 9e6).collect();
                let m = Quant::from_file_as(n, k, g, int4, Lay::Dot4, &raw, &scale);
                let bias: Vec<f32> = (0..n.div_ceil(8) * 8).map(|_| rnd() as f32 / 1e4 - 3.0).collect();
                for rows in [1, 15, 16, 17, 32, 40, 48, 63, 100] {
                    let a: Vec<f32> = (0..rows * k).map(|_| rnd() as f32 / 1e4 - 3.3).collect();
                    let (q, sa) = crate::kernels::pack_rows(&a, rows, k, g);
                    let np = n.div_ceil(8);
                    for (jp0, jp1) in [(0, np), (np / 2, np), (0, np.div_ceil(2))] {
                        let (c0, stride) = (jp0 * 8, (jp1 - jp0) * 8 + 3);
                        let (mut x, mut y) = (vec![7f32; rows * stride], vec![7f32; rows * stride]);
                        m.block4_neon(&q, &sa, rows, jp0, jp1, &bias, &mut x, c0, stride);
                        assert_eq!(block4(&m, &q, &sa, rows, jp0, jp1, &bias, &mut y, c0, stride), rows >= 16);
                        assert!(free(), "streaming mode and ZA are left");
                        if rows >= 16 {
                            let same = x.iter().zip(&y).all(|(x, y)| x.to_bits() == y.to_bits());
                            assert!(same, "{rows} x {k} x {n}, groups of {g}, int4 {int4}, panels {jp0}..{jp1}");
                        }
                    }
                }
            }
        }
    }

    /// More threads than cores, each with data of its own: the system swaps their matrix registers and moves them around.
    #[test]
    fn many_threads() {
        if !usable() {
            return;
        }
        let cores = std::thread::available_parallelism().map_or(2, |n| n.get());
        std::thread::scope(|s| {
            for t in 0..(3 * cores).min(24) {
                s.spawn(move || {
                    let (n, k, g, rows) = (64, 128, 64, 48);
                    let mut seed = t as u32 + 1;
                    let mut rnd = move || {
                        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                        seed >> 16
                    };
                    let raw: Vec<u8> = (0..n * k / 2).map(|_| rnd() as u8).collect();
                    let scale: Vec<f32> = (0..n * k / g).map(|_| rnd() as f32 / 9e6).collect();
                    let m = Quant::from_file_as(n, k, g, true, Lay::Dot4, &raw, &scale);
                    let a: Vec<f32> = (0..rows * k).map(|_| rnd() as f32 / 1e4 - 3.3).collect();
                    let (q, sa) = crate::kernels::pack_rows(&a, rows, k, g);
                    let mut x = vec![0f32; rows * n];
                    m.block4_neon(&q, &sa, rows, 0, n / 8, &[0.5; 64], &mut x, 0, n);
                    for i in 0..500 {
                        let mut y = vec![0f32; rows * n];
                        assert!(block4(&m, &q, &sa, rows, 0, n / 8, &[0.5; 64], &mut y, 0, n) && free());
                        assert!(x.iter().zip(&y).all(|(x, y)| x.to_bits() == y.to_bits()), "thread {t}, round {i}");
                        if i % 16 == 0 {
                            std::thread::yield_now();
                        }
                    }
                });
            }
        });
    }

    /// While someone else's code holds ZA, nothing is done here, and ZA stays theirs.
    #[test]
    #[allow(unsafe_code)]
    fn leaves_za_to_others() {
        if !usable() {
            return;
        }
        let m = Quant::from_file_as(16, 16, 16, true, Lay::Dot4, &[0x5a; 128], &[0.1; 16]);
        let (q, sa) = crate::kernels::pack_rows(&[1.0; 256], 16, 16, 16);
        let mut out = [7f32; 256];
        // SAFETY: `usable`; turns ZA on and off again, in which nothing is kept.
        unsafe { core::arch::asm!(".arch_extension sme2", "smstart za") };
        let (done, held) = (block4(&m, &q, &sa, 16, 0, 2, &[0.0; 16], &mut out, 0, 16), !free());
        unsafe { core::arch::asm!(".arch_extension sme2", "smstop za") };
        assert!(!done && held && free() && out == [7.0; 256]);
    }
}
