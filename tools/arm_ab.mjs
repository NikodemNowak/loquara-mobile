// Two or more builds by turns: node arm_ab.mjs <models> <fleurs> <pairs> <clips> <lang,..> <mode,..> <threads,..> <name=program[:VAR=value]>..
import { execFileSync } from "node:child_process";
import { appendFileSync } from "node:fs";
const [models, fleurs, pairs, clips, langs, modes, threads, ...builds] = process.argv.slice(2);
const all = builds.map((b) => { const [name, rest] = b.split("="), at = b.indexOf("="), [program, ...env] = b.slice(at + 1).split(":"); return { name, program, env: Object.fromEntries(env.map((e) => e.split("="))) }; });
const median = (x) => { const s = [...x].sort((a, b) => a - b), m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
const show = (x) => `${median(x).toFixed(1)} (${Math.min(...x).toFixed(1)}–${Math.max(...x).toFixed(1)})`;
const lines = [`| ms of work per s of speech | threads | ${all.map((b) => `${b.name}: wall | ${b.name}: processor`).join(" | ")} | wall, by pairs | processor, by pairs | peak MB | best a clip |`, `|---|--:|${all.map(() => "--:|--:|").join("")}--:|--:|--:|---|`];
for (const lang of langs.split(",")) for (const mode of modes.split(",")) for (const t of threads.split(",")) {
  const wall = all.map(() => []), cpu = all.map(() => []), peak = all.map(() => []), best = all.map(() => []); let audio = 1;
  for (let p = 0; p < Number(pairs); p++) {
    const order = all.map((_, i) => i), turn = [...order, ...order.toReversed()];
    const w = all.map(() => 0), c = all.map(() => 0);
    for (const i of p % 2 ? turn.toReversed() : turn) {
      const out = execFileSync(all[i].program, ["time", models, fleurs, t, mode, lang, clips], { encoding: "utf8", env: { ...process.env, ...all[i].env } });
      const get = (k) => Number(new RegExp(`${k}=([0-9.]+)`).exec(out)[1]);
      audio = get("audio"); /each (.*)/.exec(out)[1].split(" ").forEach((v, j) => { best[i][j] = Math.min(best[i][j] ?? 9e9, Number(v)); });
      w[i] += get("wall") / get("audio") * 500; c[i] += get("cpu") / get("audio") * 500; peak[i].push(get("peak"));
    }
    all.forEach((_, i) => { wall[i].push(w[i]); cpu[i].push(c[i]); });
  }
  const ratio = (x) => all.slice(1).map((_, i) => { const r = x[0].map((v, p) => (v / x[i + 1][p])); return `${median(r).toFixed(3)}× (${Math.min(...r).toFixed(2)}–${Math.max(...r).toFixed(2)})`; }).join(", ");
  lines.push(`| ${lang}, ${mode} | ${t} | ${all.map((_, i) => `${show(wall[i])} | ${show(cpu[i])}`).join(" | ")} | ${ratio(wall)} | ${ratio(cpu)} | ${peak.map((p) => median(p).toFixed(0)).join(" / ")} | ${best.map((b) => (b.reduce((x, y) => x + y) / audio * 1000).toFixed(2)).join(" / ")} |`);
  console.log(lines.at(-1));
}
console.log(lines.join("\n"));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${lines.join("\n")}\n`);
