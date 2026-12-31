// The 32-bit float recordings of FLEURS as 16-bit ones: node wavs.mjs <from> <to>. Ones cut off by the partial download
// are left out.
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [from, to] = process.argv.slice(2);
mkdirSync(to, { recursive: true });
const even = (x) => (Math.abs(x % 1) === 0.5 ? 2 * Math.round(x / 2) : Math.round(x));
let n = 0;
for (const name of readdirSync(from, { recursive: true }).filter((f) => f.endsWith(".wav"))) {
  const b = readFileSync(join(from, name));
  let at = 12;
  while (at + 8 <= b.length && b.toString("latin1", at, at + 4) !== "data") at += 8 + b.readUInt32LE(at + 4);
  const size = at + 8 <= b.length ? b.readUInt32LE(at + 4) : Infinity;
  if (at + 8 + size > b.length) continue;
  if (b.readUInt16LE(20) !== 3 || b.readUInt32LE(24) !== 16000) throw new Error(`${name}: not 16 kHz float`);
  const o = Buffer.alloc(44 + size / 2);
  o.write("RIFF", 0, "latin1");
  o.writeUInt32LE(36 + size / 2, 4);
  o.write("WAVEfmt ", 8, "latin1");
  o.writeUInt32LE(16, 16);
  o.writeUInt16LE(1, 20);
  o.writeUInt16LE(1, 22);
  o.writeUInt32LE(16000, 24);
  o.writeUInt32LE(32000, 28);
  o.writeUInt16LE(2, 32);
  o.writeUInt16LE(16, 34);
  o.write("data", 36, "latin1");
  o.writeUInt32LE(size / 2, 40);
  for (let i = 0; i < size / 4; i++) o.writeInt16LE(Math.max(-32768, Math.min(32767, even(b.readFloatLE(at + 8 + 4 * i) * 32768))), 44 + 2 * i);
  writeFileSync(join(to, name.split(/[\\/]/).pop()), o);
  n++;
}
console.log(`${n} recordings`);
