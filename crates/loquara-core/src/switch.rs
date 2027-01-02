//! State and audio helpers for switching languages during a live stream.

use tinyasr::Word;

pub(crate) const SECOND: usize = 16_000;
/// Recognizer frame step used when searching for a quiet cut point.
const FRAME: usize = 640;
/// Four frames (0.16 s) averaged when locating the quietest moment around a boundary.
const QUIET_FRAMES: usize = 4;

/// Tracks recent audio and switch state for both turn-boundary and rolling checks.
pub(crate) struct Switcher {
    pub(crate) turn_audio: Vec<f32>,
    pub(crate) turn_start: usize,
    /// Number of finalized words in `Live::words` before the pending turn began.
    pub(crate) turn_word_mark: usize,
    /// Session generation when `turn_word_mark` was captured.
    pub(crate) turn_gen: u64,
    pub(crate) turn_unchecked: usize,
    pub(crate) turn_pending: bool,
    pub(crate) recent: Vec<f32>,
    pub(crate) since_switch: usize,
    pub(crate) slide_unchecked: usize,
    pub(crate) cooldown: usize,
    pub(crate) streak: Option<(String, usize)>,
    /// Consecutive confident rolling checks agreeing with the active language.
    confident_hits: u32,
}

impl Switcher {
    /// Minimum speech before checking a new turn after a sentence ends.
    pub(crate) const TURN_CHECK: usize = SECOND * 5 / 4;
    pub(crate) const TURN_SURE: usize = 2 * SECOND;
    pub(crate) const TURN_SHORT: usize = SECOND / 2;
    pub(crate) const TURN_MAX: usize = 4 * SECOND;

    /// Rolling window for pause-free language changes.
    pub(crate) const SLIDE_WINDOW: usize = 2 * SECOND;
    /// Fast rolling cadence right after start, switch, or uncertainty.
    const SLIDE_STEP: usize = SECOND;
    /// Slower rolling cadence during steady single-language speech.
    const SLIDE_STEP_STEADY: usize = 3 * SECOND;
    const STEADY_HITS: u32 = 3;
    pub(crate) const SLIDE_MIN_SPEECH: usize = SECOND * 6 / 5;

    pub(crate) const RECENT_KEEP: usize = 8 * SECOND;
    pub(crate) const BACKTRACK_STEP: usize = SECOND;
    pub(crate) const BACKTRACK_MIN_SPEECH: usize = SECOND / 2;
    /// Search radius around the backtracked switch point when looking for a pause or word gap.
    const CUT_SEARCH: usize = SECOND;
    /// RMS below which a 4-frame window counts as a real pause between turns.
    const PAUSE_RMS: f32 = 0.012;

    /// Wait briefly after a rejected candidate so we do not thrash on borderline windows.
    pub(crate) const REJECT_COOLDOWN: usize = SECOND;

    /// Minimum gain (nats) of the candidate recognizer's own score (`logp + 0.7 * n_tokens`).
    pub(crate) const ASR_MARGIN_TURN: f32 = 1.0;
    pub(crate) const ASR_MARGIN_SLIDE: f32 = 1.0;
    /// Extra hysteresis (nats) favoring the active language after adding the language-ID prior.
    pub(crate) const FIT_HYS_TURN: f32 = 1.0;
    pub(crate) const FIT_HYS_SLIDE: f32 = 1.5;

    /// Skip voice detection and language ID on near-silent rolling windows.
    const SILENCE_RMS: f32 = 1e-4;
    /// Cheap pre-filter energy threshold before invoking Silero VAD at a turn start.
    const LOUD_RMS: f32 = 0.005;

    pub(crate) fn new(audio: &[f32]) -> Self {
        let mut s = Self {
            turn_audio: Vec::new(),
            turn_start: 0,
            turn_word_mark: 0,
            turn_gen: 0,
            turn_unchecked: 0,
            turn_pending: false,
            recent: Vec::new(),
            since_switch: 0,
            slide_unchecked: 0,
            cooldown: 0,
            streak: None,
            confident_hits: 0,
        };
        s.sync_recent(audio);
        s
    }

    pub(crate) fn sync_recent(&mut self, audio: &[f32]) {
        self.recent.clear();
        let skip = audio.len().saturating_sub(Self::RECENT_KEEP);
        self.recent
            .extend_from_slice(audio.get(skip..).unwrap_or(audio));
        self.since_switch = audio.len();
    }

    pub(crate) fn reset_after_switch(&mut self, audio: &[f32]) {
        self.turn_audio.clear();
        self.turn_unchecked = 0;
        self.turn_pending = false;
        self.recent.clear();
        let skip = audio.len().saturating_sub(Self::RECENT_KEEP);
        self.recent
            .extend_from_slice(audio.get(skip..).unwrap_or(audio));
        self.since_switch = audio.len();
        self.slide_unchecked = 0;
        self.cooldown = 0;
        self.streak = None;
        self.confident_hits = 0;
    }

    /// Starts monitoring a new turn from `committed_end`, seeding any speech already buffered in
    /// `recent` between the end of the last committed word and the commit event.
    pub(crate) fn begin_turn(
        &mut self,
        pos: usize,
        committed_end: usize,
        word_mark: usize,
        session_gen: u64,
    ) {
        let recent_origin = pos.saturating_sub(self.recent.len());
        let raw_start = committed_end.max(recent_origin).min(pos);
        let offset = raw_start.saturating_sub(recent_origin) / FRAME * FRAME;
        self.turn_start = recent_origin + offset;
        self.turn_audio = self.recent.get(offset..).unwrap_or_default().to_vec();
        self.turn_word_mark = word_mark;
        self.turn_gen = session_gen;
        self.turn_unchecked = self.turn_audio.len();
        self.turn_pending = true;
    }

    pub(crate) fn push(&mut self, samples: &[f32]) {
        self.recent.extend_from_slice(samples);
        let drop_n = self.recent.len().saturating_sub(Self::RECENT_KEEP);
        if drop_n > 0 {
            self.recent.drain(..drop_n);
        }
        self.since_switch += samples.len();
        self.slide_unchecked += samples.len();
        self.cooldown = self.cooldown.saturating_sub(samples.len());
        if self.turn_pending {
            self.turn_audio.extend_from_slice(samples);
            self.turn_unchecked += samples.len();
        }
    }

    pub(crate) fn slide_step(&self) -> usize {
        if self.confident_hits >= Self::STEADY_HITS {
            Self::SLIDE_STEP_STEADY
        } else {
            Self::SLIDE_STEP
        }
    }

    pub(crate) fn note_confident(&mut self, prob: f32) {
        if prob >= 0.90 {
            self.confident_hits = self.confident_hits.saturating_add(1);
        } else {
            self.confident_hits = 0;
        }
    }

    pub(crate) fn reset_confident(&mut self) {
        self.confident_hits = 0;
    }
}

pub(crate) fn is_quiet(samples: &[f32]) -> bool {
    if samples.is_empty() {
        return true;
    }
    let energy: f32 = samples.iter().map(|s| s * s).sum();
    (energy / samples.len() as f32).sqrt() < Switcher::SILENCE_RMS
}

/// Fast frame-energy estimate of how many samples may contain speech, avoiding Silero VAD on
/// pauses and short turn fragments.
pub(crate) fn loud_samples(samples: &[f32]) -> usize {
    samples
        .chunks(FRAME)
        .filter(|chunk| {
            let energy: f32 = chunk.iter().map(|s| s * s).sum();
            (energy / chunk.len() as f32).sqrt() >= Switcher::LOUD_RMS
        })
        .map(<[f32]>::len)
        .sum()
}

pub(crate) fn collect_ranges(audio: &[f32], ranges: &[(usize, usize)]) -> Vec<f32> {
    let total: usize = ranges.iter().map(|(a, b)| b.saturating_sub(*a)).sum();
    let mut out = Vec::with_capacity(total);
    for &(a, b) in ranges {
        if let Some(sl) = audio.get(a..b.min(audio.len())) {
            out.extend_from_slice(sl);
        }
    }
    out
}

/// Finds the best cut point near `approx` inside `[min_cut, recent_end]`. Prefers a real silent
/// pause (lowest 4-frame energy across the search window) so a garbled first word of the new
/// language is not kept in the old part; otherwise snaps to the nearest word gap in `open_words`.
pub(crate) fn quiet_cut(
    recent: &[f32],
    recent_origin: usize,
    approx: usize,
    min_cut: usize,
    open_words: &[Word],
    live_origin: usize,
) -> usize {
    let recent_end = recent_origin + recent.len();
    let lo = approx
        .saturating_sub(Switcher::CUT_SEARCH)
        .max(min_cut)
        .max(recent_origin)
        .min(recent_end);
    let hi = approx
        .saturating_add(Switcher::CUT_SEARCH)
        .min(recent_end)
        .max(lo);

    // Search the whole window for the quietest 4-frame span first (matches `Live::next_sentence`).
    let slice = recent
        .get(lo - recent_origin..hi - recent_origin)
        .unwrap_or_default();
    let frames: Vec<&[f32]> = slice.chunks_exact(FRAME).collect();
    let quietest = if frames.len() >= QUIET_FRAMES {
        frames
            .windows(QUIET_FRAMES)
            .map(|ws| ws.iter().copied().flatten().map(|s| s * s).sum::<f32>())
            .enumerate()
            .min_by(|(_, a), (_, b)| a.total_cmp(b))
    } else {
        None
    };
    if let Some((idx, energy)) = quietest {
        let rms = (energy / (QUIET_FRAMES * FRAME) as f32).sqrt();
        if rms <= Switcher::PAUSE_RMS {
            return (lo + (idx + QUIET_FRAMES / 2) * FRAME).clamp(min_cut, recent_end);
        }
    }

    // Continuous speech without a clear pause: pick the nearest word gap in `open_words`.
    let mut best_gap: Option<(usize, usize)> = None;
    for pair in open_words.windows(2) {
        let (Some(prev), Some(next)) = (pair.first(), pair.get(1)) else {
            continue;
        };
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let g0 = live_origin + (prev.end.clamp(0.0, 1e9) * SECOND as f32).round() as usize;
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let g1 = live_origin + (next.start.clamp(0.0, 1e9) * SECOND as f32).round() as usize;
        let mid = g0.midpoint(g1.max(g0));
        if mid >= lo && mid <= hi {
            let dist = mid.abs_diff(approx);
            if best_gap.is_none_or(|(best_d, _)| dist < best_d) {
                best_gap = Some((dist, mid));
            }
        }
    }
    if let Some((_, mid)) = best_gap {
        return mid.clamp(min_cut, recent_end);
    }
    if let Some((idx, _)) = quietest {
        return (lo + (idx + QUIET_FRAMES / 2) * FRAME).clamp(min_cut, recent_end);
    }
    approx.clamp(min_cut, recent_end)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(text: &str, start: f32, end: f32) -> Word {
        Word {
            text: text.to_owned(),
            start,
            end,
            join: false,
        }
    }

    #[test]
    fn begin_turn_keeps_audio_since_committed_end() {
        let mut s = Switcher::new(&[]);
        // Push 4 s of audio tagged with its sample index.
        let audio: Vec<f32> = (0..4 * SECOND).map(|i| i as f32).collect();
        s.push(&audio);
        // Last committed word ended at 2.5 s while the commit arrived at 4.0 s.
        let committed_end = 2 * SECOND + SECOND / 2;
        s.begin_turn(4 * SECOND, committed_end, 7, 2);
        assert!(s.turn_pending);
        assert_eq!(s.turn_word_mark, 7);
        assert_eq!(s.turn_gen, 2);
        assert!(s.turn_start <= committed_end);
        assert!(s.turn_audio.len() >= 3 * SECOND / 2);
        assert_eq!(s.turn_audio[0], s.turn_start as f32);
    }

    #[test]
    fn quiet_cut_lands_in_silence_gap_between_words() {
        let mut recent = vec![0.5f32; 4 * SECOND];
        // Carve a 0.4 s silent gap at 2.0..2.4 s.
        recent[2 * SECOND..2 * SECOND + 6_400].fill(0.0);
        let words = [word("hello", 1.0, 2.0), word("world", 2.4, 3.0)];
        let cut = quiet_cut(&recent, 0, 2 * SECOND + 8_000, 0, &words, 0);
        assert!(
            (2 * SECOND..=2 * SECOND + 6_400).contains(&cut),
            "expected cut in silent gap, got {cut}"
        );
    }

    #[test]
    fn quiet_cut_falls_back_to_energy_without_words() {
        let mut recent = vec![0.4f32; 4 * SECOND];
        recent[SECOND + 3_200..SECOND + 9_600].fill(0.0);
        let cut = quiet_cut(&recent, 0, 2 * SECOND, 0, &[], 0);
        assert!(
            (SECOND + 3_200..=SECOND + 9_600).contains(&cut),
            "expected cut in quiet audio, got {cut}"
        );
    }

    #[test]
    fn slide_step_slows_after_confident_streak() {
        let mut s = Switcher::new(&[]);
        assert_eq!(s.slide_step(), SECOND);
        s.note_confident(0.95);
        s.note_confident(0.95);
        assert_eq!(s.slide_step(), SECOND);
        s.note_confident(0.95);
        assert_eq!(s.slide_step(), 3 * SECOND);
        s.reset_confident();
        assert_eq!(s.slide_step(), SECOND);
    }

    #[test]
    fn detects_quiet_windows() {
        assert!(is_quiet(&[]));
        assert!(is_quiet(&vec![0.0; 1600]));
        assert!(!is_quiet(&vec![0.01; 1600]));
        assert_eq!(loud_samples(&vec![0.0; 1600]), 0);
        assert_eq!(loud_samples(&vec![0.05; 1600]), 1600);
    }
}
