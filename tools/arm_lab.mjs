// Writes lab.rs: loops of SIMD instructions alone, to see what a core can do. node tools/arm_lab.mjs > lab.rs
const loops = [];
const add = (name, macs, body, need = '') => loops.push({ name, macs, body, need });
const range = n => [...Array(n).keys()];
// sums v0.., activations and weights after them
for (const chains of [8, 12, 16, 20, 24]) {
  add(`sdot ${chains} chains, no loads`, 16 * 48, range(48).map(i => `sdot v${i % chains}.4s, v30.16b, v31.16b`));
  add(`sdot by element ${chains} chains`, 16 * 48, range(48).map(i => `sdot v${i % chains}.4s, v30.16b, v31.4b[${i % 4}]`));
  add(`smmla ${chains} chains, no loads`, 32 * 48, range(48).map(i => `smmla v${i % chains}.4s, v30.16b, v31.16b`), 'i8mm');
  add(`fmla ${chains} chains`, 4 * 48, range(48).map(i => `fmla v${i % chains}.4s, v30.4s, v31.4s`));
}
// R rows x 8 outputs of 16 k, weights unpacked: w in x0, rows from x1 on, one a register
const tile = (R, ends, order) => {
  const o = [];
  const acc = (r, h) => 2 * r + h, x = r => 2 * R + r, w = h => (3 * R + h);
  o.push(...range(R).map(r => `ldr q${x(r)}, [x${1 + r}], #16`));
  for (const l of range(4)) {
    o.push(l < 3 ? `ldp q${w(0)}, q${w(1)}, [x0], #32` : `ldp q${w(0)}, q${w(1)}, [x0], #32`);
    if (order) for (const r of range(R)) for (const h of [0, 1]) o.push(`sdot v${acc(r, h)}.4s, v${w(h)}.16b, v${x(r)}.4b[${l}]`);
    else for (const h of [0, 1]) for (const r of range(R)) o.push(`sdot v${acc(r, h)}.4s, v${w(h)}.16b, v${x(r)}.4b[${l}]`);
  }
  return o;
};
for (const R of [4, 5, 6, 7, 8]) { add(`sdot tile ${R} rows, loads`, 16 * 8 * R, tile(R, 0, true)); add(`sdot tile ${R} rows, loads, by vector`, 16 * 8 * R, tile(R, 0, false)); }
const mm = P => { const o = range(P).map(p => `ldr q${4 * P + 4 + p}, [x${1 + p}], #16`); for (const i of range(4)) { o.push(`ldr q${4 * P + i}, [x0], #16`); for (const p of range(P)) o.push(`smmla v${4 * p + i}.4s, v${4 * P + 4 + p}.16b, v${4 * P + i}.16b`); } return o; };
for (const P of [1, 2, 3, 4]) add(`smmla tile ${P} pairs, loads`, 8 * 8 * 2 * P, mm(P), 'i8mm');
for (const [n, t] of [['mov', i => `mov v${i % 24}.16b, v31.16b`], ['ldr q', i => `ldr q${i % 24}, [x0]`], ['ldp q', i => `ldp q${i % 12 * 2}, q${i % 12 * 2 + 1}, [x0]`], ['str q', i => `str q${i % 24}, [x0, #${16 * (i % 16)}]`], ['stp q', i => `stp q${i % 12 * 2}, q${i % 12 * 2 + 1}, [x0, #${32 * (i % 8)}]`],
  ['scvtf', i => `scvtf v${i % 24}.4s, v31.4s`], ['fcvtas', i => `fcvtas v${i % 24}.4s, v31.4s`], ['fcvtzs #23', i => `fcvtzs v${i % 24}.4s, v31.4s, #23`], ['frintm', i => `frintm v${i % 24}.4s, v31.4s`], ['fmul', i => `fmul v${i % 24}.4s, v31.4s, v30.4s`], ['fmla', i => `fmla v${i % 24}.4s, v31.4s, v30.4s`], ['fmax', i => `fmax v${i % 24}.4s, v31.4s, v30.4s`], ['fabs', i => `fabs v${i % 24}.4s, v31.4s`],
  ['shl.16b', i => `shl v${i % 24}.16b, v31.16b, #4`], ['add.4s', i => `add v${i % 24}.4s, v31.4s, v30.4s`], ['and', i => `and v${i % 24}.16b, v31.16b, v30.16b`], ['uzp1', i => `uzp1 v${i % 24}.8h, v31.8h, v30.8h`], ['sqxtn', i => `sqxtn v${i % 24}.4h, v31.4s`], ['zip1.2d', i => `zip1 v${i % 24}.2d, v31.2d, v30.2d`],
  ['smlal', i => `smlal v${i % 24}.8h, v31.8b, v30.8b`], ['smull', i => `smull v${i % 24}.8h, v31.8b, v30.8b`], ['sadalp', i => `sadalp v${i % 24}.4s, v31.8h`], ['fdiv', i => `fdiv v${i % 24}.4s, v31.4s, v30.4s`], ['mul.8h', i => `mul v${i % 24}.8h, v31.8h, v30.8h`], ['mla.8h', i => `mla v${i % 24}.8h, v31.8h, v30.8h`], ['mla.16b', i => `mla v${i % 24}.16b, v31.16b, v30.16b`], ['smlal.4s', i => `smlal v${i % 24}.4s, v31.4h, v30.4h`], ['ld1r', i => `ld1r {{v${i % 24}.4s}}, [x0]`],
  ['fmla from ldr', i => i % 2 ? `fmla v${i % 48 >> 1}.4s, v31.4s, v30.4s` : `ldr q${i % 48 >> 1}, [x0]`], ['fmla from mov', i => i % 2 ? `fmla v${i % 48 >> 1}.4s, v31.4s, v30.4s` : `mov v${i % 48 >> 1}.16b, v29.16b`]])
  add(`1 op: ${n}`, 1, range(48).map(t).concat(), '');
console.log(`// cycles of loops of SIMD instructions (tools/arm_lab.mjs)
use std::{arch::asm, time::Instant};
fn clock() -> f64 { let mut best = 0f64; for _ in 0..200 { let t = Instant::now(); let mut x = 1u64; for _ in 0..20_000 { unsafe { asm!("add {x}, {x}, #1", "add {x}, {x}, #3", "add {x}, {x}, #1", "add {x}, {x}, #3", x = inout(reg) x) } } std::hint::black_box(x); best = best.max(80_000.0 / t.elapsed().as_nanos() as f64); } best }
fn main() {
    let i8mm = std::arch::is_aarch64_feature_detected!("i8mm");
    let mem = vec![1u8; 1 << 16]; let c = clock(); println!("clock {c:.3}");
    let p = (mem.as_ptr() as usize).next_multiple_of(64) + 256;
${loops.map(l => `    if ${l.need ? 'i8mm' : 'true'} {
        let mut best = f64::MAX;
        for _ in 0..30 {
            let t = Instant::now();
            for _ in 0..300 {
                unsafe { asm!(".arch_extension dotprod", ".arch_extension i8mm", "mov {n}, #32", "2:", ${l.body.map(x => JSON.stringify(x)).join(', ')}, "subs {n}, {n}, #1", "b.ne 2b", n = out(reg) _,
                    ${range(9).map(i => `inout("x${i}") p + ${i ? 16384 + 1024 * i : 0} => _`).join(', ')}, ${range(32).map(i => `out("v${i}") _`).join(', ')}, options(nostack)) }
            }
            best = best.min(t.elapsed().as_nanos() as f64);
        }
        let cycles = best * c / 9600.0;
        println!("lab {:42} {:6.2} cycles {:5.2} ops/cycle {:6.1} MAC/cycle", ${JSON.stringify(l.name)}, cycles, ${l.body.length}.0 / cycles, ${l.macs}.0 / cycles);
    }`).join('\n')}
}`);
