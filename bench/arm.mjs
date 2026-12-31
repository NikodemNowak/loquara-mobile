// Runs two builds of examples/compare.rs in turns and prints tables of what they cost. Fails if a text differs anywhere,
// or the events of a live session between the builds or numbers of threads (kernels round differently in the last bits).
// node arm.mjs <old binary> <new binary> <folder of models and recordings> <rounds>
import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";

const [oldBin, newBin, data, roundsArg] = process.argv.slice(2);
const rounds = Number(roundsArg);
if (!(rounds >= 1)) throw new Error("rounds: a number from 1");
const MODELS = { pl: "pl-cs-sk", en: "en-es-it-pt", de: "fr-de" };

function sh(cmd, ...args) {
  try {
    return execFileSync(cmd, args, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch {
    return "";
  }
}

const mac = process.platform === "darwin";
const features = mac
  ? ["DotProd", "I8MM", "SME2"].filter((f) => sh("sysctl", "-n", `hw.optional.arm.FEAT_${f}`) === "1").map((f) => f.toLowerCase())
  : (/^Features\s*:(.*)$/m.exec(readFileSync("/proc/cpuinfo", "utf8"))?.[1] ?? "").split(/\s+/).filter((f) => /^(asimddp|i8mm|sme2)$/.test(f));
const chip = mac ? sh("sysctl", "-n", "machdep.cpu.brand_string") : /^Model name:\s*(.*)$/m.exec(sh("lscpu"))?.[1];

/** One process: the models loaded, two passes; the second one counts. */
function run(bin, c) {
  const args = [c.mode, `${data}/${MODELS[c.lang]}.tzf`, `${data}/silero_vad.onnx`, `${data}/${c.lang}.wav`, c.lang, String(c.threads), "2"];
  const env = { ...process.env, SHOWN: "1" };
  if (c.kernel) env.TINYASR_KERNEL = c.kernel;
  const lines = execFileSync(bin, args, { encoding: "utf8", env }).trim().split("\n");
  if (lines.length !== 5) throw new Error(`unexpected output: ${lines.join(" | ")}`);
  const [cpu, wall, cycles, instructions, text] = lines[3].split("\t");
  const outputs = [[lines[1].split("\t")[4], lines[2]], [text, lines[4]]];
  return { load: Number(lines[0].split("\t")[2]), cpu: +cpu, wall: +wall, cycles: +cycles, instructions: +instructions, text, outputs };
}

const sorted = (v) => [...v].sort((a, b) => a - b);
const median = (v) => {
  const s = sorted(v);
  return (s[(s.length - 1) >> 1] + s[s.length >> 1]) / 2;
};
const show = (v) => `${median(v).toFixed(1)} (${Math.min(...v).toFixed(1)}–${Math.max(...v).toFixed(1)})`;
const change = (a, b) => `${((median(b) / median(a) - 1) * 100).toFixed(1)}%`;

const results = [];
const seen = new Map(); // what a recording gave the first time: the text, and the events per kernel
const wrong = new Set();
/** Compares what a run gave with the first one of its recording. */
function check(c, variant, got) {
  const kernel = variant.kernel ?? "default";
  for (const [text, events] of got.outputs) {
    for (const [key, value] of [[c.lang, text], [`${c.lang} ${c.mode}, ${kernel} kernel`, events]]) {
      if (!seen.has(key)) seen.set(key, value);
      if (value !== seen.get(key)) wrong.add(`${key}, ${c.threads} threads, ${variant.name}: ${value}`);
    }
  }
}

/** Runs the variants of one case in turns, every other round in the opposite order. */
function turns(c, variants) {
  const runs = variants.map(() => []);
  for (let r = 0; r < rounds; r++) {
    const order = variants.map((_, i) => i);
    if (r % 2) order.reverse();
    for (const i of order) {
      const got = run(variants[i].bin, { ...c, ...variants[i] });
      runs[i].push(got);
      check(c, variants[i], got);
    }
  }
  variants.forEach((v, i) => results.push({ ...c, variant: v.name, runs: runs[i] }));
  return (field) => runs.map((all) => all.map((x) => x[field]));
}

const out = [];
const print = (line = "") => {
  out.push(line);
  console.log(line);
};
const cores = os.cpus().length;
const many = Math.min(4, Math.max(2, cores - 1));

print(`## ${chip || "unknown processor"}, ${cores} cores`);
print();
print(`${os.type()} ${os.release()}; features: ${features.join(", ") || "none of dot product, i8mm, SME2"}; ${rounds} rounds in turns; median (min–max), ms.`);
print();
print("### Old and new revision");
print();
print("| Recording | Mode | Threads | Load old | Load new | Change | Time old | Time new | Change | CPU old | CPU new | Change |");
print("|---|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|");
for (const lang of Object.keys(MODELS)) {
  for (const mode of ["live", "full"]) {
    for (const threads of [1, many]) {
      const get = turns({ lang, mode, threads }, [{ name: "old", bin: oldBin }, { name: "new", bin: newBin }]);
      const cells = ["load", "wall", "cpu"].flatMap((f) => {
        const [a, b] = get(f);
        return [show(a), show(b), change(a, b)];
      });
      print(`| ${lang} | ${mode} | ${threads} | ${cells.join(" | ")} |`);
    }
  }
}

const kernels = ["neon", ...(features.some((f) => f === "dotprod" || f === "asimddp") ? ["dot"] : []), ...["i8mm", "sme2"].filter((f) => features.includes(f))];
print();
print("### Kernels and threads of the new revision (pl, live)");
print();
print("| Kernel | Threads | Time | CPU | M cycles | M instructions |");
print("|---|--:|--:|--:|--:|--:|");
for (let threads = 1; threads <= Math.min(4, cores); threads++) {
  const variants = kernels.map((kernel) => ({ name: kernel, kernel, bin: newBin }));
  const get = turns({ lang: "pl", mode: "live", threads }, variants);
  const [wall, cpu, cycles, instructions] = ["wall", "cpu", "cycles", "instructions"].map(get);
  const count = (v) => (median(v) ? median(v).toFixed(0) : "–");
  variants.forEach((v, i) => print(`| ${v.name} | ${threads} | ${show(wall[i])} | ${show(cpu[i])} | ${count(cycles[i])} | ${count(instructions[i])} |`));
}

// every kernel of this processor on every recording, once in each revision (the old one has no sme2)
for (const lang of Object.keys(MODELS)) {
  for (const mode of ["live", "full"]) {
    for (const kernel of kernels) {
      for (const [name, bin] of [["old", oldBin], ["new", newBin]]) {
        if (kernel !== "sme2" || bin === newBin) check({ lang, mode, threads: many }, { name, kernel, bin }, run(bin, { lang, mode, threads: many, kernel }));
      }
    }
  }
}

print();
print("### Output");
print();
for (const [key, value] of seen) if (!value.endsWith("0000000000000000")) print(`- ${key}: ${value}`);
print();
print(wrong.size ? `**Different output:**\n${[...wrong].map((w) => `- ${w}`).join("\n")}` : "Every run gave the same text, and each kernel the same live events in both revisions and with any number of threads.");

writeFileSync("arm.md", `${out.join("\n")}\n`);
writeFileSync("arm.json", JSON.stringify({ chip, cores, features, rounds, results }));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${out.join("\n")}\n`);
if (wrong.size) process.exitCode = 1;
