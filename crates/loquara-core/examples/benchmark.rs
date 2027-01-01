//! Measures recognition on real speech with the models that are installed.
//!
//! ```sh
//! cargo run --release --example benchmark -- quality <models> [<clips>]
//! cargo run --release --example benchmark -- live <models> <clips> [<language>...]
//! ```
//!
//! `quality` prints the word error rate for clips made worse in many ways: of TinyASR with the gain
//! by the highest peak that Loquara had before, of `Recognizer::transcribe`, and of a `Stream`.
//! `live` plays clips, or a single one, to a `Stream` in real time and prints how long the text takes
//! to appear and how often it changes. The languages are those it may choose from.
//!
//! A clip is a 16-bit mono 16 kHz WAV named `<language>.wav` or `<language>-<anything>.wav`, with
//! what is said in a `.txt` next to it.
#![allow(
    clippy::restriction,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]

use std::collections::BTreeMap;
use std::f32::consts::PI;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use loquara_core::audio::condition;
use loquara_core::catalogue::packs_for;
use loquara_core::recognizer::Recognizer;
use loquara_core::store;
use loquara_core::stream::Stream;
use tinyasr::{DEFAULT_BEAM, Models, Transcription};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
        ["quality", models] => quality(
            Path::new(models),
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/audio"),
        ),
        ["quality", models, clips] => quality(Path::new(models), Path::new(clips)),
        ["live", models, clips, ref languages @ ..] => {
            live(Path::new(models), Path::new(clips), languages);
        }
        _ => eprintln!("see the top of benchmark.rs"),
    }
}

struct Clip {
    path: PathBuf,
    language: String,
}

impl Clip {
    fn new(path: PathBuf) -> Self {
        let name = path.file_stem().unwrap().to_str().unwrap();
        let language = name.split('-').next().unwrap().to_owned();
        Self { path, language }
    }

    fn samples(&self) -> Vec<f32> {
        std::fs::read(&self.path).unwrap()[44..]
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| f32::from(i16::from_le_bytes(*b)) / 32_768.0)
            .collect()
    }

    fn words(&self) -> Vec<String> {
        words(&std::fs::read_to_string(self.path.with_extension("txt")).unwrap())
    }
}

/// Clips in the languages of the installed packs.
fn clips_in(directory: &Path, models: &Path) -> Vec<Clip> {
    let installed = store::installed(models);
    let mut clips: Vec<Clip> = std::fs::read_dir(directory)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|e| e == "wav"))
        .map(Clip::new)
        .filter(|clip| {
            let packs = packs_for(&clip.language);
            packs
                .iter()
                .any(|p| installed.iter().any(|i| i.key == p.key))
        })
        .collect();
    clips.sort_by(|a, b| a.path.cmp(&b.path));
    clips
}

// Quality

const WAYS: [&str; 3] = ["before", "now", "stream"];

fn quality(models: &Path, clips: &Path) {
    let clips = clips_in(clips, models);
    let next = AtomicUsize::new(0);
    let errors: Mutex<BTreeMap<(usize, &str), [usize; 3]>> = Mutex::default();
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get() / 2);
    std::thread::scope(|scope| {
        for _ in 0..threads.clamp(1, clips.len().max(1)) {
            scope.spawn(|| {
                let recognizer = Arc::new(Mutex::new(Recognizer::new(models.to_owned(), 1)));
                let mut before: Option<(&str, Models)> = None;
                while let Some(clip) = clips.get(next.fetch_add(1, Ordering::Relaxed)) {
                    if before.as_ref().is_none_or(|b| b.0 != clip.language) {
                        before = Some((&clip.language, load(models, &clip.language)));
                    }
                    let engine = &before.as_ref().unwrap().1;
                    let expected = clip.words();
                    for (i, (name, samples)) in conditions(&clip.samples()).iter().enumerate() {
                        let texts = [
                            transcribe_as_before(engine, &clip.language, samples),
                            transcribe(&recognizer, &clip.language, samples),
                            stream(&recognizer, &clip.language, samples),
                        ];
                        let found = texts.map(|text| edits(&words(&text), &expected));
                        let mut errors = errors.lock().unwrap();
                        let sum = errors.entry((i, name)).or_default();
                        (0..sum.len()).for_each(|way| sum[way] += found[way]);
                    }
                }
            });
        }
    });

    let count: usize = clips.iter().map(|clip| clip.words().len()).sum();
    println!("Word error rate in %, {} clips, {count} words", clips.len());
    println!("{:16}{:>8}{:>8}{:>8}", "", WAYS[0], WAYS[1], WAYS[2]);
    for ((_, name), sum) in errors.into_inner().unwrap() {
        print!("{name:16}");
        for errors in sum {
            print!("{:8.1}", 100.0 * errors as f32 / count as f32);
        }
        println!();
    }
}

fn load(root: &Path, language: &str) -> Models {
    let packs = packs_for(language);
    let installed = store::installed(root);
    let pack = packs
        .into_iter()
        .find(|p| installed.iter().any(|i| i.key == p.key))
        .unwrap();
    let files = store::pack_files(root, pack);
    Models::load_file(files.model, files.vad).unwrap()
}

fn transcribe_as_before(models: &Models, language: &str, samples: &[f32]) -> String {
    let peak = samples.iter().fold(0.0_f32, |max, s| max.max(s.abs()));
    let gain = if (0.003..0.7).contains(&peak) {
        (0.7 / peak).min(16.0)
    } else {
        1.0
    };
    let mut transcription = Transcription::new(models, language, DEFAULT_BEAM).unwrap();
    transcription.push(&scale(samples, gain));
    transcription.finish();
    let words: Vec<String> = transcription.flatten().map(|word| word.text).collect();
    words.join(" ")
}

fn transcribe(recognizer: &Mutex<Recognizer>, language: &str, samples: &[f32]) -> String {
    let mut recognizer = recognizer.lock().unwrap();
    recognizer
        .transcribe(samples, &[language], &[])
        .unwrap()
        .text
}

fn stream(recognizer: &Arc<Mutex<Recognizer>>, language: &str, samples: &[f32]) -> String {
    let mut stream = Stream::start(recognizer.clone(), &[language], &[]).unwrap();
    let started = Instant::now();
    for (i, piece) in samples.chunks(1600).enumerate() {
        // Four times as fast as speech: a stream saves work when it falls behind.
        let due = Duration::from_millis(25 * i as u64);
        std::thread::sleep(due.saturating_sub(started.elapsed()));
        stream.push(piece).unwrap();
    }
    stream.finish().unwrap().text
}

/// Lower case without punctuation.
fn words(text: &str) -> Vec<String> {
    text.to_lowercase()
        .replace('-', " ")
        .split_whitespace()
        .map(|word| word.chars().filter(|c| c.is_alphanumeric()).collect())
        .filter(|word: &String| !word.is_empty())
        .collect()
}

/// Words to replace, insert or delete.
fn edits(found: &[String], expected: &[String]) -> usize {
    let mut row: Vec<usize> = (0..=expected.len()).collect();
    for (i, word) in found.iter().enumerate() {
        let mut diagonal = std::mem::replace(&mut row[0], i + 1);
        for (j, other) in expected.iter().enumerate() {
            let replaced = diagonal + usize::from(word != other);
            diagonal = row[j + 1];
            row[j + 1] = replaced.min(row[j] + 1).min(diagonal + 1);
        }
    }
    row[expected.len()]
}

// Speed

/// How the text of one clip appeared. All times are in seconds.
#[derive(Default)]
struct Appearance {
    /// From the start of the first word to the first text.
    first: f32,
    /// From the end of each word to when something was shown in its place, ...
    shown: Vec<f32>,
    /// ... to when it was right and stayed so, ...
    settled: Vec<f32>,
    /// ... and to when it was in a phrase.
    is_final: Vec<f32>,
    /// Shown words that were replaced or taken back, ...
    changes: usize,
    /// ... without those that were the last one then, and perhaps not said to the end yet.
    old_changes: usize,
    words: usize,
    errors: usize,
    finish: Duration,
    slowest_push: Duration,
}

/// Plays the clips in real time, several at once if it is a directory.
fn live(models: &Path, clips: &Path, languages: &[&str]) {
    let clips = if clips.is_dir() {
        clips_in(clips, models)
    } else {
        vec![Clip::new(clips.to_owned())]
    };
    let next = AtomicUsize::new(0);
    let results: Mutex<Vec<Appearance>> = Mutex::default();
    std::thread::scope(|scope| {
        for _ in 0..clips.len().min(8) {
            scope.spawn(|| {
                let threads = if clips.len() == 1 { 0 } else { 1 };
                let recognizer = Recognizer::new(models.to_owned(), threads);
                let recognizer = Arc::new(Mutex::new(recognizer));
                while let Some(clip) = clips.get(next.fetch_add(1, Ordering::Relaxed)) {
                    let result = play(models, &recognizer, clip, languages);
                    results.lock().unwrap().push(result);
                }
            });
        }
    });
    let results = results.into_inner().unwrap();

    let words: usize = results.iter().map(|r| r.words).sum();
    let percent = |count: usize| 100.0 * count as f32 / words as f32;
    println!("{} clips, {words} words, in seconds:", results.len());
    println!("{:14}{:>8}{:>8}{:>8}", "", "median", "90 %", "most");
    let all = |of: fn(&Appearance) -> &[f32]| results.iter().flat_map(of).copied().collect();
    print_delays("first text", results.iter().map(|r| r.first).collect());
    print_delays("word shown", all(|r| &r.shown));
    print_delays("word settled", all(|r| &r.settled));
    print_delays("word final", all(|r| &r.is_final));
    let finish = results.iter().map(|r| r.finish.as_secs_f32()).collect();
    print_delays("finish", finish);
    let slowest_push = results.iter().map(|r| r.slowest_push).max();
    println!("slowest push {:?}", slowest_push.unwrap_or_default());
    let changes = results.iter().map(|r| r.changes).sum();
    println!("changed after shown: {:.1} % of words", percent(changes));
    let changes = results.iter().map(|r| r.old_changes).sum();
    println!("without the last word: {:.1} %", percent(changes));
    let errors = results.iter().map(|r| r.errors).sum();
    println!("word error rate {:.1} %", percent(errors));
}

fn print_delays(name: &str, mut delays: Vec<f32>) {
    delays.sort_by(f32::total_cmp);
    let at = |part: f32| delays[((delays.len() - 1) as f32 * part) as usize];
    println!("{name:14}{:8.2}{:8.2}{:8.2}", at(0.5), at(0.9), at(1.0));
}

fn play(
    models: &Path,
    recognizer: &Arc<Mutex<Recognizer>>,
    clip: &Clip,
    languages: &[&str],
) -> Appearance {
    let samples = clip.samples();
    let only = [clip.language.as_str()];
    let languages = if languages.is_empty() {
        &only
    } else {
        languages
    };
    recognizer.lock().unwrap().preload(languages).unwrap();
    let mut stream = Stream::start(recognizer.clone(), languages, &[]).unwrap();

    let mut result = Appearance::default();
    let started = Instant::now();
    let now = || started.elapsed().as_secs_f32();
    let mut phrases = String::new();
    // What was on the screen from when on, and how many words of it were final.
    let mut screens: Vec<(f32, usize, Vec<String>)> = Vec::new();
    for (i, piece) in samples.chunks(1600).enumerate() {
        let due = Duration::from_millis(100 * (i as u64 + 1));
        std::thread::sleep(due.saturating_sub(started.elapsed()));
        let pushed = Instant::now();
        let update = stream.push(piece).unwrap();
        result.slowest_push = result.slowest_push.max(pushed.elapsed());
        for phrase in update.phrases {
            phrases.push_str(&phrase);
            phrases.push(' ');
        }
        let is_final = words(&phrases);
        let screen = words(&(phrases.clone() + &update.tentative));
        if screens
            .last()
            .is_none_or(|(_, n, s)| (*n, s) != (is_final.len(), &screen))
        {
            screens.push((now(), is_final.len(), screen));
        }
    }
    let ended = Instant::now();
    let text = words(&stream.finish().unwrap().text);
    result.finish = ended.elapsed();
    screens.push((now(), text.len(), text.clone()));

    for pair in screens.windows(2) {
        let (before, after) = (&pair[0].2, &pair[1].2);
        let kept = matches(before, after);
        result.changes += before.len() - kept.len();
        let old = before.len().saturating_sub(1);
        result.old_changes += old - kept.iter().filter(|(i, _)| *i < old).count();
    }
    result.words = text.len();
    if clip.path.with_extension("txt").exists() {
        result.errors = edits(&text, &clip.words());
    }
    // When the words were said, as the recognition of the whole clip hears it.
    let engine = load(models, &clip.language);
    let mut transcription = Transcription::new(&engine, &clip.language, DEFAULT_BEAM).unwrap();
    transcription.push(&condition(&samples));
    transcription.finish();
    let spoken: Vec<_> = transcription.flatten().collect();
    let heard: Vec<String> = spoken.iter().map(|w| words(&w.text).concat()).collect();
    result.first = screens
        .iter()
        .find(|s| !s.2.is_empty())
        .map_or(0.0, |s| s.0)
        - spoken.first().map_or(0.0, |w| w.start);
    for (i, k) in matches(&text, &heard) {
        let since = |time: f32| time - spoken[k].end;
        let shown = screens.iter().find(|s| s.2.len() > i).unwrap();
        result.shown.push(since(shown.0));
        let wrong = screens.iter().rposition(|s| s.2.get(i) != Some(&text[i]));
        result
            .settled
            .push(since(screens[wrong.map_or(0, |w| w + 1)].0));
        let is_final = screens.iter().find(|s| s.1 > i).unwrap();
        result.is_final.push(since(is_final.0));
    }
    result
}

/// Places of the words that two texts have in common, in order.
fn matches(a: &[String], b: &[String]) -> Vec<(usize, usize)> {
    let same = a.iter().zip(b).take_while(|(a, b)| a == b).count();
    let mut pairs: Vec<_> = (0..same).map(|i| (i, i)).collect();
    let (a, b) = (&a[same..], &b[same..]);
    let mut longest = vec![vec![0_usize; b.len() + 1]; a.len() + 1];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            longest[i][j] = if a[i] == b[j] {
                longest[i + 1][j + 1] + 1
            } else {
                longest[i + 1][j].max(longest[i][j + 1])
            };
        }
    }
    let (mut i, mut j) = (0, 0);
    while i < a.len() && j < b.len() {
        if a[i] == b[j] {
            pairs.push((same + i, same + j));
            (i, j) = (i + 1, j + 1);
        } else if longest[i + 1][j] >= longest[i][j + 1] {
            i += 1;
        } else {
            j += 1;
        }
    }
    pairs
}

// Making clips worse

/// The clip at -23 dBFS and what microphones and rooms do to it.
fn conditions(clip: &[f32]) -> Vec<(&'static str, Vec<f32>)> {
    let clip = &scale(clip, decibels(-23.0) / rms(clip));
    let quieter = |by: f32| scale(clip, decibels(-by));
    let far = scale(&add_noise(&reverb(clip), 15.0), decibels(-25.0));
    let mut near_then_far = clip.clone();
    let half = clip.len() / 2;
    near_then_far[half..].copy_from_slice(&quieter(40.0)[half..]);
    let rumble =
        |(i, s): (usize, &f32)| s + 0.05 + 0.08 * (i as f32 * 2.0 * PI * 30.0 / 16e3).sin();

    [
        ("clean", clip.clone()),
        ("-20 dB", quieter(20.0)),
        ("-30 dB", quieter(30.0)),
        ("-40 dB", quieter(40.0)),
        ("-50 dB", quieter(50.0)),
        ("reverb", reverb(clip)),
        ("far", far.clone()),
        ("near, then far", near_then_far),
        ("noise 20 dB", add_noise(clip, 20.0)),
        ("noise 10 dB", add_noise(clip, 10.0)),
        ("noise 5 dB", add_noise(clip, 5.0)),
        ("click, -30 dB", add_click(&quieter(30.0))),
        ("click, -40 dB", add_click(&quieter(40.0))),
        ("click, far", add_click(&far)),
        ("headset", headset(clip)),
        ("headset, -30 dB", headset(&quieter(30.0))),
        ("clipping", scale(clip, decibels(25.0))),
        (
            "rumble, -20 dB",
            quieter(20.0).iter().enumerate().map(rumble).collect(),
        ),
    ]
    .into_iter()
    .map(|(name, samples)| (name, as_16_bits(&samples)))
    .collect()
}

fn decibels(change: f32) -> f32 {
    10_f32.powf(change / 20.0)
}

fn rms(samples: &[f32]) -> f32 {
    (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
}

fn scale(samples: &[f32], gain: f32) -> Vec<f32> {
    samples.iter().map(|s| s * gain).collect()
}

fn as_16_bits(samples: &[f32]) -> Vec<f32> {
    let rounded = |s: &f32| (s * 32_768.0).round().clamp(-32_768.0, 32_767.0) / 32_768.0;
    samples.iter().map(rounded).collect()
}

/// The same numbers from -1 to 1 every time.
fn random(mut state: u64) -> impl Iterator<Item = f32> {
    std::iter::repeat_with(move || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state >> 40) as f32 / (1_u32 << 23) as f32 - 1.0
    })
}

/// Pink noise, like that of a fan or a street.
fn add_noise(clip: &[f32], speech_over_noise: f32) -> Vec<f32> {
    let (mut a, mut b, mut c) = (0.0, 0.0, 0.0);
    let noise: Vec<f32> = random(0x9e37_79b9_7f4a_7c15)
        .take(clip.len())
        .map(|white| {
            a = 0.997_65 * a + white * 0.099_046;
            b = 0.963 * b + white * 0.296_516_4;
            c = 0.57 * c + white * 1.052_691_3;
            a + b + c + white * 0.184_8
        })
        .collect();
    let gain = rms(clip) / rms(&noise) * decibels(-speech_over_noise);
    clip.iter().zip(noise).map(|(s, n)| s + n * gain).collect()
}

/// A room with 0.6 s of reverberation, from a distance where it is 3 dB louder than the voice.
fn reverb(clip: &[f32]) -> Vec<f32> {
    const LENGTH: usize = 9600;
    let mut echoes: Vec<f32> = random(0xd1b5_4a32_d192_ed03)
        .take(LENGTH)
        .enumerate()
        .map(|(i, r)| r * decibels(-60.0 * i as f32 / LENGTH as f32))
        .collect();
    echoes[..80].fill(0.0);
    let gain = decibels(3.0) / echoes.iter().map(|e| e * e).sum::<f32>().sqrt();
    let mut room = clip.to_vec();
    for (delay, echo) in echoes.iter().enumerate().skip(80) {
        for (out, s) in room[delay.min(clip.len())..].iter_mut().zip(clip) {
            *out += s * echo * gain;
        }
    }
    let gain = rms(clip) / rms(&room);
    scale(&room, gain)
}

/// 10 ms of a loud click after a third of the clip.
fn add_click(clip: &[f32]) -> Vec<f32> {
    let mut out = clip.to_vec();
    for (i, s) in out[clip.len() / 3..].iter_mut().take(160).enumerate() {
        let side = if i % 16 < 8 { 0.9 } else { -0.9 };
        *s += side * decibels(-0.2 * i as f32);
    }
    out
}

/// The 300 to 3400 Hz of a Bluetooth headset, without its codec.
fn headset(clip: &[f32]) -> Vec<f32> {
    let below_3400 = low_pass(clip, 3400.0);
    let below_300 = low_pass(&below_3400, 300.0);
    let difference = |(a, b): (&f32, &f32)| a - b;
    below_3400.iter().zip(&below_300).map(difference).collect()
}

fn low_pass(clip: &[f32], frequency: f32) -> Vec<f32> {
    const HALF: usize = 128;
    let width = 2.0 * frequency / 16_000.0;
    let taps: Vec<f32> = (0..=2 * HALF)
        .map(|i| {
            let t = PI * (i as f32 - HALF as f32);
            let sinc = if t == 0.0 {
                width
            } else {
                (width * t).sin() / t
            };
            sinc * (0.54 + 0.46 * (t / HALF as f32).cos())
        })
        .collect();
    let mut padded = vec![0.0; HALF];
    padded.extend_from_slice(clip);
    padded.resize(padded.len() + HALF, 0.0);
    padded
        .windows(taps.len())
        .map(|window| window.iter().zip(&taps).map(|(s, t)| s * t).sum())
        .collect()
}
