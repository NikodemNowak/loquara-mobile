//! Preparing microphone audio for recognition, and telling the user how to be heard better.
//!
//! All levels are in dBFS.

use std::collections::VecDeque;

use serde::Serialize;

/// 20 ms at 16 kHz. Loudness is measured and the gain changed once per block.
const BLOCK: usize = 320;
const BLOCKS_PER_SECOND: usize = 50;
/// What the measurements look back on.
const WINDOW: usize = 3 * BLOCKS_PER_SECOND;
/// Audio is held back at most this long until the first speech is measured, so that the gain fits
/// the first word too.
const DELAY: usize = BLOCKS_PER_SECOND / 2;

/// Loudness of speech the recognizer gets. It copes with louder speech, so nothing is turned down.
const TARGET: f32 = -25.0;
const MAX_GAIN: f32 = 40.0;
/// No block is raised above this.
const LOUDEST: f32 = -15.0;
/// Fastest changes of the gain per block. Down is faster, because too loud speech gets clipped.
const STEP_UP: f32 = 0.4;
const STEP_DOWN: f32 = 2.0;

/// Evens out a recording, whatever pieces it comes in.
///
/// Takes away rumble and raises quiet speech. The gain follows the speech only: it stays as it is
/// during pauses, steady noise and clicks.
#[derive(Default)]
pub struct Conditioner {
    high_pass: HighPass,
    /// Filtered samples that wait for their gain.
    delayed: VecDeque<f32>,
    block: Block,
    window: Window,
    /// None until something was said.
    gain: Option<f32>,
    /// What the last sample was multiplied by.
    factor: Option<f32>,
    adviser: Adviser,
    /// Loudest block since the last call of [`Self::take_level`].
    loudest: Option<f32>,
}

impl Conditioner {
    /// Returns what is ready. Something is held back only before the first words.
    pub fn push(&mut self, samples: &[f32]) -> Vec<f32> {
        let mut out = Vec::with_capacity(samples.len() + BLOCK);
        for &raw in samples {
            // A single huge one would never leave the filter.
            let raw = if raw.is_finite() {
                raw.clamp(-4.0, 4.0)
            } else {
                0.0
            };
            let sample = self.high_pass.next(raw);
            self.delayed.push_back(sample);
            if self.block.add(raw, sample) {
                self.measure();
                let is_ready = self.gain.is_some() || self.window.speech(SOME_SPEECH).is_some();
                let held = if is_ready { 0 } else { DELAY * BLOCK };
                while self.delayed.len() > held {
                    self.release(&mut out);
                }
            }
        }
        out
    }

    /// The rest of the audio.
    pub fn finish(mut self) -> Vec<f32> {
        let mut out = Vec::with_capacity(self.delayed.len());
        while !self.delayed.is_empty() {
            self.release(&mut out);
        }
        out
    }

    /// How loud it got since the last call, from 0 to 1.
    pub fn take_level(&mut self) -> f32 {
        // The last one again when no block was completed in between.
        let last = || self.window.blocks.back().map(|block| block.level);
        let level = self.loudest.take().or_else(last).unwrap_or(SILENCE);
        ((level + 60.0) / 50.0).clamp(0.0, 1.0)
    }

    pub fn advice(&self) -> Option<Advice> {
        self.adviser.advice
    }

    fn measure(&mut self) {
        let measured = std::mem::take(&mut self.block).measured();
        let loudest = self.loudest.unwrap_or(SILENCE);
        self.loudest = Some(loudest.max(measured.level));
        self.window.add(measured);
        self.adviser.update(&self.window);
    }

    fn release(&mut self, out: &mut Vec<f32>) {
        let before = self.gain;
        let speech = match before {
            None => self.window.speech(SOME_SPEECH),
            // Not everything that stands out in a pause is speech.
            Some(_) => self.window.speech(ENOUGH_SPEECH),
        };
        if let Some(speech) = speech {
            let wanted = (TARGET - speech).clamp(0.0, MAX_GAIN);
            self.gain = Some(before.map_or(wanted, |gain| {
                gain + (wanted - gain).clamp(-STEP_DOWN, STEP_UP)
            }));
        }
        // Whoever starts to speak after some noise is not measured yet, but must not be clipped.
        let blocks = &self.window.blocks;
        let block = blocks.get(blocks.len() - self.delayed.len() / BLOCK);
        let highest = block.map_or(MAX_GAIN, |block| (LOUDEST - block.level).max(0.0));
        let to = 10_f32.powf(self.gain.unwrap_or(0.0).min(highest) / 20.0);
        let from = self.factor.replace(to).unwrap_or(to);
        let count = self.delayed.len().min(BLOCK);
        out.extend(self.delayed.drain(..count).enumerate().map(|(i, s)| {
            let gain = from + (to - from) * i as f32 / BLOCK as f32;
            (s * gain).clamp(-1.0, 1.0)
        }));
    }
}

/// The whole recording at once.
pub fn condition(samples: &[f32]) -> Vec<f32> {
    let mut conditioner = Conditioner::default();
    let mut out = conditioner.push(samples);
    out.extend(conditioner.finish());
    out
}

/// Level of blocks with nothing but zeros.
const SILENCE: f32 = -120.0;
/// Below this no microphone is connected: even in the quietest room they hiss.
const DIGITAL_SILENCE: f32 = -95.0;
/// Speech stands out this much from the noise.
const SPEECH_OVER_NOISE: f32 = 8.0;
/// Blocks of speech for a first idea of how loud somebody speaks. A click is shorter.
const SOME_SPEECH: usize = WINDOW / 10;
/// Blocks of speech to be sure.
const ENOUGH_SPEECH: usize = WINDOW / 5;

#[derive(Default)]
struct Block {
    energy: f32,
    samples: usize,
    clipped: usize,
}

impl Block {
    /// True when the block is complete.
    fn add(&mut self, raw: f32, filtered: f32) -> bool {
        self.energy += filtered * filtered;
        self.clipped += usize::from(raw.abs() >= 0.99);
        self.samples += 1;
        self.samples == BLOCK
    }

    fn measured(self) -> Measured {
        let power = self.energy / BLOCK as f32;
        Measured {
            level: (10.0 * power.log10()).max(SILENCE),
            is_clipped: self.clipped >= 4,
        }
    }
}

#[derive(Clone, Copy)]
struct Measured {
    level: f32,
    is_clipped: bool,
}

/// The last few seconds.
#[derive(Default)]
struct Window {
    blocks: VecDeque<Measured>,
    /// Levels from low to high.
    sorted: Vec<f32>,
}

impl Window {
    fn add(&mut self, block: Measured) {
        if self.blocks.len() == WINDOW {
            self.blocks.pop_front();
        }
        self.blocks.push_back(block);
        self.sorted.clear();
        self.sorted.extend(self.blocks.iter().map(|b| b.level));
        self.sorted.sort_unstable_by(f32::total_cmp);
    }

    /// Level of the background: the pauses between words are enough to hear it.
    fn noise(&self) -> f32 {
        // The hiss of a microphone counts as a quiet room, also when it is lower.
        let quiet = self.sorted.get(self.sorted.len() / 10);
        quiet.map_or(-80.0, |level| level.max(-80.0))
    }

    /// Level of the speech, if there are at least that many blocks of it.
    fn speech(&self, at_least: usize) -> Option<f32> {
        let from = self.noise() + SPEECH_OVER_NOISE;
        let quieter = self.sorted.partition_point(|&level| level < from);
        let count = self.sorted.len() - quieter;
        let level = self.sorted.get(quieter + count * 3 / 4).copied();
        level.filter(|_| count >= at_least)
    }
}

/// What the user could do to be understood better.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Advice {
    /// The microphone delivers nothing at all.
    Silent,
    TooQuiet,
    TooNoisy,
    TooLoud,
}

/// Turns the measurements into advice that does not flicker.
#[derive(Default)]
struct Adviser {
    advice: Option<Advice>,
    /// Blocks in a row that called for something else than `advice`.
    against: usize,
    zeros: usize,
    has_heard: bool,
}

impl Adviser {
    fn update(&mut self, window: &Window) {
        let is_zero = window
            .blocks
            .back()
            .is_some_and(|b| b.level < DIGITAL_SILENCE);
        self.zeros = if is_zero { self.zeros + 1 } else { 0 };
        self.has_heard |= !is_zero;
        // Some headsets send zeros in pauses, so later it takes longer to be sure.
        let long = if self.has_heard { 3 } else { 1 } * BLOCKS_PER_SECOND;
        if self.zeros >= long {
            (self.advice, self.against) = (Some(Advice::Silent), 0);
            return;
        }
        if self.advice == Some(Advice::Silent) {
            self.advice = None;
        }
        let next = self.wanted(window);
        self.against = if next == self.advice {
            0
        } else {
            self.against + 1
        };
        if self.against >= 2 * BLOCKS_PER_SECOND {
            (self.advice, self.against) = (next, 0);
        }
    }

    /// Advice that is already given has easier conditions to stay.
    fn wanted(&self, window: &Window) -> Option<Advice> {
        let limit = |advice, start: f32, stay: f32| {
            if self.advice == Some(advice) {
                stay
            } else {
                start
            }
        };
        let clipped = window.blocks.iter().filter(|b| b.is_clipped).count() as f32;
        if clipped >= limit(Advice::TooLoud, 20.0, 5.0) {
            return Some(Advice::TooLoud);
        }
        let noise = window.noise();
        let Some(speech) = window.speech(ENOUGH_SPEECH) else {
            let is_noisy = noise > limit(Advice::TooNoisy, -38.0, -42.0);
            return is_noisy.then_some(Advice::TooNoisy);
        };
        if speech < limit(Advice::TooQuiet, -57.0, -52.0) {
            return Some(Advice::TooQuiet);
        }
        // Close to the noise: whoever is loud enough can only look for a quieter place.
        let given = self.advice.unwrap_or(Advice::TooNoisy);
        let is_drowned = speech - noise < limit(given, 14.0, 16.0);
        is_drowned.then_some(if speech < -40.0 {
            Advice::TooQuiet
        } else {
            Advice::TooNoisy
        })
    }
}

/// Second-order Butterworth filter at 60 Hz. Takes away DC and rumble, which are below any voice.
#[derive(Default)]
struct HighPass {
    a: f32,
    b: f32,
}

impl HighPass {
    fn next(&mut self, x: f32) -> f32 {
        const B: f32 = 0.983_477_2;
        const A1: f32 = -1.966_681_4;
        const A2: f32 = 0.967_227_4;
        let y = B * x + self.a;
        self.a = -2.0 * B * x - A1 * y + self.b;
        self.b = B * x - A2 * y;
        y
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]

    use proptest::prelude::*;

    use super::*;

    proptest! {
        #![proptest_config(ProptestConfig { failure_persistence: None, ..ProptestConfig::default() })]

        #[test]
        fn recovers_from_any_sound(broken in prop::collection::vec(prop::num::f32::ANY, 1..2000)) {
            let mut conditioner = Conditioner::default();
            let mut out = conditioner.push(&broken);
            let level = conditioner.take_level();
            prop_assert!((0.0..=1.0).contains(&level));
            out.extend(conditioner.push(&speech(4.0, -25.0)));
            out.extend(conditioner.finish());
            prop_assert_eq!(out.len(), broken.len() + 4 * SECOND);
            prop_assert!(out.iter().all(|s| s.abs() <= 1.0));
            prop_assert!(level_of_syllable(&out[out.len() - 4 * SECOND..]) > -35.0);
        }
    }

    /// The loudest 200 ms of the last second.
    fn level_of_syllable(samples: &[f32]) -> f32 {
        let last = &samples[samples.len() - SECOND..];
        last.windows(3200)
            .step_by(320)
            .map(level)
            .fold(SILENCE, f32::max)
    }

    const SECOND: usize = 16_000;

    fn level(samples: &[f32]) -> f32 {
        10.0 * (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).log10()
    }

    /// Hiss at the given level.
    fn noise(seconds: f32, level: f32) -> Vec<f32> {
        let mut state = level.to_bits();
        let amplitude = 3_f32.sqrt() * 10_f32.powf(level / 20.0);
        (0..(seconds * SECOND as f32) as usize)
            .map(|_| {
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                (state as f32 / u32::MAX as f32 * 2.0 - 1.0) * amplitude
            })
            .collect()
    }

    /// Syllables of 200 ms at the given level with 100 ms between them, over quiet hiss.
    fn speech(seconds: f32, level: f32) -> Vec<f32> {
        let mut samples = noise(seconds, level);
        for (i, sample) in samples.iter_mut().enumerate() {
            if i % 4800 >= 3200 {
                *sample *= 0.01;
            }
        }
        samples
    }

    fn advice(samples: &[f32]) -> Option<Advice> {
        let mut conditioner = Conditioner::default();
        conditioner.push(samples);
        conditioner.advice()
    }

    #[test]
    fn keeps_every_sample_whatever_the_pieces() {
        let input = speech(3.0, -50.0);
        let whole = condition(&input);
        assert_eq!(whole.len(), input.len());
        for size in [1, 159, 320, 5000] {
            let mut conditioner = Conditioner::default();
            let mut out = Vec::new();
            for piece in input.chunks(size) {
                out.extend(conditioner.push(piece));
            }
            out.extend(conditioner.finish());
            assert_eq!(out, whole);
        }
        assert!(condition(&[]).is_empty());
        assert_eq!(condition(&[0.1]).len(), 1);
    }

    #[test]
    fn replaces_broken_samples() {
        let out = condition(&[f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 0.0, 9.0]);
        assert_eq!(&out[..4], &[0.0; 4]);
        assert_eq!(out[4], 1.0);
    }

    #[test]
    fn raises_quiet_speech_from_the_first_word() {
        let out = condition(&speech(6.0, -55.0));
        for syllable in [&out[..3200], &out[14_400..17_600], &out[86_400..89_600]] {
            assert!(
                (level(syllable) - TARGET).abs() < 2.0,
                "{}",
                level(syllable)
            );
        }
    }

    #[test]
    fn leaves_loud_speech_and_noise_alone() {
        let input = speech(3.0, -15.0);
        let change = level(&condition(&input)) - level(&input);
        assert!(change.abs() < 0.5, "{change}");
        for loudness in [-70.0, -40.0] {
            let hiss = noise(10.0, loudness);
            assert!((level(&condition(&hiss)) - loudness).abs() < 0.5);
        }
    }

    #[test]
    fn a_click_does_not_change_the_gain() {
        let mut input = speech(6.0, -55.0);
        input[SECOND..][..160].fill(0.9);
        let out = condition(&input);
        assert!((level(&out[19_200..22_400]) - TARGET).abs() < 2.0);
        assert!(out.iter().all(|s| s.abs() <= 1.0));
    }

    #[test]
    fn does_not_raise_the_background_in_pauses() {
        let mut input = speech(5.0, -25.0);
        let pause = input.len();
        input.extend(noise(20.0, -70.0));
        // Something creaks now and then.
        for creak in input[pause..].chunks_mut(3 * SECOND) {
            creak[..4800].copy_from_slice(&noise(0.3, -50.0));
        }
        let out = condition(&input);
        assert!(level(&out[pause..]) - level(&input[pause..]) < 0.5);
        assert_eq!(advice(&input), None);
    }

    #[test]
    fn does_not_clip_speech_after_something_quiet() {
        let mut input = speech(2.0, -65.0);
        let start = input.len();
        input.extend(speech(1.0, -20.0));
        let out = condition(&input);
        assert!(level(&out[start - 4800..start]) > -40.0);
        assert!(level(&out[start + BLOCK..start + 3200]) < LOUDEST + 1.0);
    }

    #[test]
    fn takes_away_an_offset_and_rumble() {
        let rumble: Vec<f32> = (0..SECOND)
            .map(|i| 0.2 + 0.1 * (i as f32 * 0.006).sin())
            .collect();
        assert!(level(&condition(&rumble)[SECOND / 2..]) < level(&rumble) - 25.0);
    }

    #[test]
    fn advises_what_to_change() {
        assert_eq!(advice(&speech(5.0, -25.0)), None);
        assert_eq!(advice(&noise(5.0, -65.0)), None);
        assert_eq!(advice(&speech(5.0, -65.0)), Some(Advice::TooQuiet));
        assert_eq!(advice(&noise(5.0, -30.0)), Some(Advice::TooNoisy));
        let noisy: Vec<f32> = speech(5.0, -25.0)
            .iter()
            .zip(noise(5.0, -35.0))
            .map(|(s, n)| s + n)
            .collect();
        assert_eq!(advice(&noisy), Some(Advice::TooNoisy));
        let shouting: Vec<f32> = speech(5.0, 0.0)
            .iter()
            .map(|s| s.clamp(-1.0, 1.0))
            .collect();
        assert_eq!(advice(&shouting), Some(Advice::TooLoud));
    }

    #[test]
    fn notices_a_dead_microphone() {
        assert_eq!(advice(&vec![0.0; SECOND / 2]), None);
        assert_eq!(advice(&vec![0.0; SECOND]), Some(Advice::Silent));
        let mut input = speech(3.0, -25.0);
        input.resize(input.len() + 2 * SECOND, 0.0);
        assert_eq!(advice(&input), None);
        input.resize(input.len() + 2 * SECOND, 0.0);
        assert_eq!(advice(&input), Some(Advice::Silent));
        input.extend(speech(1.0, -25.0));
        assert_eq!(advice(&input), None);
    }

    #[test]
    fn advice_does_not_flicker() {
        // Around the limit, a little above and below it.
        let input: Vec<f32> = (0..20)
            .flat_map(|i| speech(1.5, if i % 2 == 0 { -58.0 } else { -56.0 }))
            .collect();
        let mut conditioner = Conditioner::default();
        let mut changes = 0;
        let mut last = None;
        for piece in input.chunks(BLOCK) {
            conditioner.push(piece);
            changes += usize::from(conditioner.advice() != last);
            last = conditioner.advice();
        }
        assert!(changes <= 1, "{changes}");
    }

    #[test]
    fn meters_the_loudness() {
        let mut conditioner = Conditioner::default();
        assert_eq!(conditioner.take_level(), 0.0);
        conditioner.push(&noise(0.1, -35.0));
        assert!((conditioner.take_level() - 0.5).abs() < 0.05);
        conditioner.push(&[0.0; 10]);
        assert!((conditioner.take_level() - 0.5).abs() < 0.05);
        conditioner.push(&vec![0.0; 1600]);
        conditioner.take_level();
        assert!(conditioner.take_level() < 0.1);
    }
}
