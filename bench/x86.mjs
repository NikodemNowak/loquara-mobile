// Compares two builds of the engine's examples/stages.rs on this processor: times in turns, then every recording of a
// folder. Fails if the new one gives another result than the old one, whatever the kernel.
// node x86.mjs <old binary> <new binary> <cpu binary> <data> <fleurs folder> <language> <hashes of an i7-13700KF>
import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";

const [oldBin, newBin, cpuBin, data, folder, lang, reference] = process.argv.slice(2);
const ROUNDS = Number(process.env.ROUNDS ?? 11);
const MODELS = { pl: "pl-cs-sk", cs: "pl-cs-sk", en: "en-es-it-pt", de: "fr-de" };
const features = execFileSync(cpuBin, { encoding: "utf8" }).trim().split(/\s+/);
const has512 = ["avx512f", "avx512bw", "avx512dq", "avx512vl"].every((f) => features.includes(f));

const out = [];
function print(line = "") {
  out.push(line);
  console.log(line);
}
const stages = (v, recording, l, ...options) =>
  execFileSync(v.bin, [`${data}/${MODELS[l]}.tzf`, `${data}/silero_vad.onnx`, `${data}/tinylid.bin`, l, recording, ...options, ...v.options], {
    encoding: "utf8",
    env: { ...process.env, ...v.env },
    maxBuffer: 1 << 28,
  }).trim().split("\n");

const old = { name: "old", bin: oldBin, env: {}, options: [] };
const now = { ...old, name: "new", bin: newBin };
const mapped = { ...now, name: "new, mapped weights", options: ["map=1"] };
const int256 = { ...now, name: "new, integer kernels without AVX-512", env: { TINYASR_INT_X86: "any" } };
const all256 = { ...now, name: "new, no AVX-512 at all", env: { TINYASR_X86: "avx2" } };
const avx2 = { ...now, name: "new, AVX2 without VNNI", env: { TINYASR_X86: "avx2", TINYASR_INT_X86: "avx2" } };
const variants = [old, now, mapped, ...(has512 ? [int256, all256] : features.includes("avxvnni") ? [avx2] : [])];

let failed = false;
const median = (v) => {
  const s = [...v].sort((a, b) => a - b);
  return (s[(s.length - 1) >> 1] + s[s.length >> 1]) / 2;
};

print(`## ${os.cpus()[0].model.trim()}, ${os.cpus().length} logical processors, ${process.platform}, ${lang}`);
print();
print(`Features: ${features.join(", ")}`);
print();
print("| Threads | Stage | Version | Median ms | Min–max | To old | To new |");
print("|--:|---|---|--:|---|--:|--:|");
const raw = [];
for (const [threads, list] of [[1, variants], [4, variants.filter((v) => v !== mapped && v !== int256)]]) {
  for (const stage of ["file", "live", "lid", "load"]) {
    if (threads > 1 && stage === "load") continue;
    const runs = list.map(() => []);
    let same;
    for (let r = 0; r < ROUNDS; r++) {
      const order = list.map((_, i) => i);
      if (r % 2) order.reverse();
      for (const i of order) {
        const lines = stages(list[i], `${data}/pl.wav`, "pl", "runs=1", `only=${stage}`, `threads=${threads}`);
        const [, , ms, bits] = lines.find((l) => l.startsWith(`${stage}\t`)).split("\t");
        runs[i].push(parseFloat(ms));
        same ??= bits;
        if (same !== bits) {
          failed = true;
          print(`DIFFERENT: ${stage}, ${list[i].name}: ${bits}, first ${same}`);
        }
      }
    }
    list.forEach((v, i) => {
      const to = (j) => `${((median(runs[i]) / median(runs[j]) - 1) * 100).toFixed(1)}%`;
      print(`| ${threads} | ${stage} | ${v.name} | ${median(runs[i]).toFixed(1)} | ${Math.min(...runs[i]).toFixed(1)}–${Math.max(...runs[i]).toFixed(1)} | ${to(0)} | ${to(1)} |`);
      raw.push({ threads, stage, version: v.name, ms: runs[i] });
    });
  }
}

print();
print(`### Every recording (${lang})`);
print();
const table = (lines) => new Map(lines.map((l) => l.trimEnd().split("\t")).map(([name, ...rest]) => [name, rest]));
const results = variants.map((v) => table(stages(v, folder, lang, `threads=${Math.min(4, os.cpus().length)}`)));
const names = [...results[0].keys()];
if (names.length < 50) throw new Error(`only ${names.length} recordings`);
const COLUMNS = ["file bits", "live bits", "language bits", "file text", "live text"];
const count = (a, b, c) => names.filter((n) => b.has(n) && a.get(n)[c] === b.get(n)[c]).length;
const cells = (a, b, columns) => columns.map((_, c) => `${count(a, b, c)}/${names.length}`).join(" | ");
print(`| Compared with old | ${COLUMNS.join(" | ")} |`);
print(`|---|${"--:|".repeat(COLUMNS.length)}`);
variants.slice(1).forEach((v, i) => {
  print(`| ${v.name} | ${cells(results[0], results[i + 1], COLUMNS)} |`);
  if (COLUMNS.some((_, c) => count(results[0], results[i + 1], c) !== names.length)) failed = true;
});
print(`| old, on an i7-13700KF with Windows | ${cells(results[0], table(readFileSync(reference, "utf8").trim().split("\n")), COLUMNS.slice(0, 3))} | – | – |`);
print();
print(failed ? "**Different results.**" : "The same results from every version.");

writeFileSync("x86.md", `${out.join("\n")}\n`);
writeFileSync("x86.json", JSON.stringify({ cpu: os.cpus()[0].model, features, platform: process.platform, raw }));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${out.join("\n")}\n`);
if (failed) process.exitCode = 1;
