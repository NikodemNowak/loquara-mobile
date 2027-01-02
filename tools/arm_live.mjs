// Interleaved live A/B of two `live` binaries. node tools/arm_live.mjs <a> <b> <models> <fleurs> [n] [pairs]
import { execFileSync } from "node:child_process";
import { appendFileSync, readFileSync, writeFileSync } from "node:fs";

const [a, b, models, fleurs, nArg, pairsArg] = process.argv.slice(2);
const n = Number(nArg ?? 8);
const pairs = Number(pairsArg ?? 7);
if (!a || !b || !models || !fleurs) throw new Error("usage: arm_live.mjs a b models fleurs [n] [pairs]");

function run(bin, args) {
  return execFileSync(bin, args, { encoding: "utf8" });
}
function parseTime(text) {
  const line = text.trim().split(/\r?\n/).filter((l) => l.startsWith("time ")).pop();
  return { wall: Number(/wall=([0-9.]+)/.exec(line)[1]), cpu: Number(/cpu=([0-9.]+)/.exec(line)[1]) };
}
function median(xs) {
  const s = [...xs].sort((x, y) => x - y);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}
function spread(xs) {
  return `${Math.min(...xs).toFixed(3)}–${Math.max(...xs).toFixed(3)}`;
}

const rows = [];
const lines = [
  "| | threads | A wall | B wall | A CPU | B CPU | wall B/A | texts |",
  "|---|--:|--:|--:|--:|--:|--:|---|",
];
for (const lang of ["pl", "en"]) {
  for (const threads of [1, 4]) {
    const aw = [], bw = [], ac = [], bc = [];
    for (let p = 0; p < pairs; p++) {
      const order = p % 2 ? [b, a, a, b] : [a, b, b, a];
      for (const bin of order) {
        const t = parseTime(run(bin, ["time", models, fleurs, lang, String(n), String(threads)]));
        (bin === a ? aw : bw).push(t.wall);
        (bin === a ? ac : bc).push(t.cpu);
      }
    }
    const ta = `texts-a-${lang}-${threads}.tsv`;
    const tb = `texts-b-${lang}-${threads}.tsv`;
    run(a, ["texts", models, fleurs, lang, String(n), String(threads), ta]);
    run(b, ["texts", models, fleurs, lang, String(n), String(threads), tb]);
    const same = readFileSync(ta, "utf8") === readFileSync(tb, "utf8") ? "same" : "DIFFER";
    const row = {
      lang, threads,
      a_wall: median(aw), b_wall: median(bw), a_cpu: median(ac), b_cpu: median(bc),
      a_wall_spread: spread(aw), b_wall_spread: spread(bw),
      same,
    };
    rows.push(row);
    lines.push(`| ${lang} | ${threads} | ${row.a_wall.toFixed(3)} (${row.a_wall_spread}) | ${row.b_wall.toFixed(3)} (${row.b_wall_spread}) | ${row.a_cpu.toFixed(3)} | ${row.b_cpu.toFixed(3)} | ${(row.b_wall / row.a_wall).toFixed(3)} | ${same} |`);
    if (same !== "same") process.exitCode = 1;
  }
}
const report = lines.join("\n");
console.log(report);
writeFileSync("arm-live.json", JSON.stringify(rows, null, 2));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${report}\n`);
