// How threads wait and which steps are split: variants of the build with threads.patch, in turns.
// node threads.mjs <binary> <folder of models and recordings> <rounds>
import { execFileSync } from "node:child_process";
import { appendFileSync } from "node:fs";

const [bin, data, rounds] = process.argv.slice(2);
const VARIANTS = [
  { name: "1 thread", threads: 1 },
  ...[2, 3].flatMap((threads) => [
    { name: `${threads} threads`, threads },
    { name: `${threads} threads, timed spin`, threads, env: { BENCH_TIMED: "1" } },
    { name: `${threads} threads, steps from 2^21`, threads, env: { BENCH_MIN_WORK: "21" } },
    { name: `${threads} threads, steps from 2^23`, threads, env: { BENCH_MIN_WORK: "23" } },
    { name: `${threads} threads, timed spin, steps from 2^21`, threads, env: { BENCH_TIMED: "1", BENCH_MIN_WORK: "21" } },
  ]),
];
const median = (v) => {
  const s = [...v].sort((a, b) => a - b);
  return (s[(s.length - 1) >> 1] + s[s.length >> 1]) / 2;
};
const show = (v) => `${median(v).toFixed(1)} (${Math.min(...v).toFixed(1)}–${Math.max(...v).toFixed(1)})`;
const out = ["### Threads (pl), ms", "", "| Mode | Variant | Time | CPU |", "|---|---|--:|--:|"];
let different = false;
for (const mode of ["live", "full"]) {
  const runs = VARIANTS.map(() => []);
  let first;
  for (let r = 0; r < Number(rounds); r++) {
    const order = VARIANTS.map((_, i) => (i + r) % VARIANTS.length);
    if (r % 2) order.reverse();
    for (const i of order) {
      const v = VARIANTS[i];
      const args = [mode, `${data}/pl-cs-sk.tzf`, `${data}/silero_vad.onnx`, `${data}/pl.wav`, "pl", String(v.threads), "2"];
      const lines = execFileSync(bin, args, { encoding: "utf8", env: { ...process.env, SHOWN: "1", ...v.env } }).trim().split("\n");
      const [cpu, wall, , , text] = lines[3].split("\t");
      runs[i].push({ cpu: +cpu, wall: +wall });
      first ??= text + lines[4];
      different ||= first !== text + lines[4];
    }
  }
  VARIANTS.forEach((v, i) => out.push(`| ${mode} | ${v.name} | ${show(runs[i].map((x) => x.wall))} | ${show(runs[i].map((x) => x.cpu))} |`));
}
out.push("", different ? "**Different output.**" : "The same output from all.", "");
console.log(out.join("\n"));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${out.join("\n")}\n`);
appendFileSync("arm.md", `\n${out.join("\n")}\n`);
if (different) process.exitCode = 1;
