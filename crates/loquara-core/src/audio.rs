//! Preparing microphone audio for recognition.

const TARGET_PEAK: f32 = 0.70;
const MIN_SPEECH_PEAK: f32 = 0.003;
const MAX_GAIN: f32 = 16.0;

/// Raises quiet recordings to about -3 dBFS so the voice activity detector does not miss speech.
///
/// The gain is capped at 16x (+24 dB) and skipped for near-silent clips (peak below -50 dBFS), so
/// room noise is never blown up into something that sounds like speech.
pub fn normalize(samples: &[f32]) -> Vec<f32> {
    let finite = |s: f32| if s.is_finite() { s } else { 0.0 };
    let peak = samples
        .iter()
        .map(|&s| finite(s).abs())
        .fold(0.0_f32, f32::max);
    let gain = if (MIN_SPEECH_PEAK..TARGET_PEAK).contains(&peak) {
        (TARGET_PEAK / peak).min(MAX_GAIN)
    } else {
        1.0
    };
    samples.iter().map(|&s| finite(s) * gain).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn peak(samples: &[f32]) -> f32 {
        samples.iter().fold(0.0, |max, s| max.max(s.abs()))
    }

    #[test]
    fn handles_empty_input() {
        assert!(normalize(&[]).is_empty());
    }

    #[test]
    fn replaces_non_finite_samples_with_silence() {
        let out = normalize(&[f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 0.1, -0.1]);
        assert_eq!(&out[..3], &[0.0; 3]);
        assert!((out[3] - 0.70).abs() < 1e-5);
        assert!((out[4] + 0.70).abs() < 1e-5);
        assert_eq!(normalize(&[f32::NAN, 0.85]), [0.0, 0.85]);
    }

    #[test]
    fn caps_the_gain_for_very_quiet_speech() {
        assert!((peak(&normalize(&[0.02, -0.02, 0.01])) - 0.32).abs() < 1e-5);
    }

    #[test]
    fn leaves_loud_and_silent_audio_untouched() {
        for clip in [[0.80, -0.75, 0.25], [0.0005, -0.0005, 0.0]] {
            assert_eq!(normalize(&clip), clip);
        }
    }
}
