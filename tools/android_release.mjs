// Uses the release build on the connected emulator as somebody who has just installed it: shrinking can break what works
// in the debug build that the other tests run. Downloads a language, dictates silence, opens the app again.
// node tools/android_release.mjs <release .apk for x86_64>
import { execFileSync } from "node:child_process";

const app = "io.loquara.mobile";
const adb = (...args) => execFileSync("adb", args, { encoding: "utf8", maxBuffer: 1 << 26 });
const shell = (command) => adb("shell", command).trim();
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

/** What the screen says, and where. */
function screen() {
  shell("uiautomator dump /data/local/tmp/screen.xml > /dev/null 2>&1 || true");
  const xml = shell("cat /data/local/tmp/screen.xml 2> /dev/null || true");
  return [...xml.matchAll(/<node [^>]*>/g)].flatMap(([node]) => {
    const [x0, y0, x1, y1] = node.match(/bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/)?.slice(1).map(Number) ?? [];
    return [/ text="([^"]+)"/, / content-desc="([^"]+)"/].flatMap((name) => (node.match(name) ? [{ text: node.match(name)[1], x: (x0 + x1) >> 1, y: (y0 + y1) >> 1 }] : []));
  });
}
function checkAlive() {
  const crash = shell("logcat -d -b crash");
  if (crash.includes(app)) throw new Error(`The app crashed.\n${crash}`);
}
async function expect(what, seconds = 30) {
  let seen = [];
  for (const end = Date.now() + seconds * 1000; Date.now() < end; await wait(500)) {
    checkAlive();
    seen = screen();
    const found = seen.find(({ text }) => what.test(text));
    if (found) return found;
  }
  throw new Error(`${what} is not on the screen: ${seen.map(({ text }) => text).join(" | ")}`);
}
async function tap(what, seconds) {
  const { text, x, y } = await expect(what, seconds);
  console.log(`tap: ${text}`);
  shell(`input tap ${x} ${y}`);
  await wait(1000);
}
const open = () => shell(`am start -W -n ${app}/.MainActivity`);

shell("settings put global hide_error_dialogs 1");
shell("am force-stop com.google.android.apps.nexuslauncher");
adb("install", "-r", process.argv[2]);
shell(`pm clear ${app}`);
shell(`ime disable ${app}/.ime.LoquaraImeService`);
shell(`pm grant ${app} android.permission.RECORD_AUDIO`);
shell("logcat -b all -c || true");

open();
await tap(/^Continue$/);
await tap(/^Download /);
await tap(/^Later$/); // the keyboard
await tap(/^Continue$/); // the tile
await expect(/^Say something$/, 240); // the language is there
await tap(/^Dictate$/);
await wait(4000);
await tap(/^Done$/);
await expect(/^No speech was recognized/, 60); // the model was loaded and has listened
await tap(/^Later$/);

shell(`am force-stop ${app}`);
open();
await expect(/^Dictate$/);
await wait(3000);
checkAlive();
console.log("The release build works.");
