// Compares the engine in crates/tinyasr with the original TinyASR on this computer: node bench/run.mjs [rounds]
// Needs Node 20, Git and Rust. Everything it downloads and builds goes to target/bench.
import { execFileSync } from "node:child_process";
import { appendFileSync, copyFileSync, cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync } from "node:zlib";

const ORIGINAL = "82df8aaa266baacd80f54f80459028dd24e55b31"; // dkaraush/tinyasr on 1 January 2027
const MODELS = { pl: "pl-cs-sk", en: "en-es-it-pt", de: "fr-de" };
const rounds = Number(process.argv[2] ?? 9);
if (!Number.isInteger(rounds) || rounds < 1) throw new Error("The number of rounds must be a whole number, 1 or more.");

const repo = fileURLToPath(new URL("..", import.meta.url));
const work = join(repo, "target", "bench");
const [original, ours, data] = ["original", "ours", "data"].map((name) => join(work, name));
const run = (program, args, cwd) => execFileSync(program, args, { cwd, stdio: ["ignore", "ignore", "inherit"], env: { ...process.env, RUSTFLAGS: "-Awarnings" } });

mkdirSync(data, { recursive: true });
if (!existsSync(join(original, ".git"))) run("git", ["clone", "--quiet", "--filter=blob:none", "--no-checkout", "https://github.com/dkaraush/tinyasr", original], work);
run("git", ["checkout", "--quiet", "--force", ORIGINAL], original);
rmSync(join(ours, "src"), { recursive: true, force: true });
cpSync(join(repo, "crates", "tinyasr"), ours, { recursive: true });
// The original brings these build settings itself; both get the same ones.
appendFileSync(join(original, "Cargo.toml"), "\n[workspace]\n");
appendFileSync(join(ours, "Cargo.toml"), '\n[workspace]\n\n[profile.release]\nopt-level = 3\nlto = "thin"\ncodegen-units = 1\npanic = "abort"\n');
for (const name of [...Object.values(MODELS).map((m) => `${m}.tzf`), "silero_vad.onnx"]) {
  writeFileSync(join(data, name), gunzipSync(readFileSync(join(original, "models", `${name}.gz`))));
}
const engines = [original, ours].map((folder) => {
  mkdirSync(join(folder, "examples"), { recursive: true });
  copyFileSync(join(repo, "bench", "compare.rs"), join(folder, "examples", "compare.rs"));
  run("cargo", ["build", "--quiet", "--release", "--example", "compare", "--target-dir", "target"], folder);
  return join(folder, "target", "release", "examples", process.platform === "win32" ? "compare.exe" : "compare");
});

/** One process: the time to load the models, then the second of two passes, so that nothing is measured cold. */
function measure(engine, mode, language, threads) {
  const args = [mode, join(data, `${MODELS[language]}.tzf`), join(data, "silero_vad.onnx"), join(repo, "crates/loquara-core/tests/audio", `${language}.wav`), language, threads, 2];
  const lines = execFileSync(engine, args.map(String), { encoding: "utf8" }).trim().split(/\r?\n/);
  const [time, text] = lines.at(-1).split("\t");
  return { load: Number(lines[0]), time: Number(time), text };
}
const median = (values) => {
  const sorted = values.toSorted((a, b) => a - b), middle = sorted.length >> 1;
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
};
const show = (values) => `${median(values).toFixed(0)} (${Math.min(...values).toFixed(0)}–${Math.max(...values).toFixed(0)})`;
const row = (name, threads, times, same) => `| ${name} | ${threads} | ${times.map(show).join(" | ")} | **${(median(times[0]) / median(times[1])).toFixed(2)}×** | ${same} |`;

const cores = os.cpus().length;
const many = Math.min(4, Math.max(2, process.platform === "darwin" ? cores - 1 : cores));
const report = [
  `## ${os.cpus()[0].model.trim()}, ${os.type()} ${os.arch()}, ${cores} logical cores`, "",
  `Milliseconds, median (fastest–slowest) of ${rounds} rounds. The engines take turns.`, "",
  "| | Threads | Original | Loquara | Faster | Same text |", "|---|--:|--:|--:|--:|---|",
];
for (const language of Object.keys(MODELS)) {
  for (const mode of ["live", "full"]) {
    for (const threads of [1, many]) {
      const runs = [[], []];
      for (let round = 0; round < rounds; round++) {
        for (const i of round % 2 ? [1, 0] : [0, 1]) runs[i].push(measure(engines[i], mode, language, threads));
      }
      const same = new Set(runs.flat().map((r) => r.text)).size === 1 ? "yes" : "NO";
      report.push(row(`${language}, ${mode === "live" ? "live dictation" : "whole recording"}`, threads, runs.map((r) => r.map((x) => x.time)), same));
      if (mode === "full" && threads === 1) report.push(row(`${language}, loading the model`, 1, runs.map((r) => r.map((x) => x.load)), ""));
    }
  }
}
console.log(report.join("\n"));
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${report.join("\n")}\n`);
