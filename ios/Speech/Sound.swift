import Foundation

/// Receives 16 kHz mono samples on any thread and must not keep it waiting.
typealias SampleSink = @Sendable (UnsafeBufferPointer<Float>) -> Void

/// Measures loudness at a steady rate, whatever the size of the chunks.
struct LevelMeter {
    static let levelsPerSecond = 30
    private static let samplesPerLevel = Recording.sampleRate / levelsPerSecond

    private var energy: Float = 0
    private var count = 0

    /// Returns the levels completed by `samples`, from 0 (silence) to 1.
    mutating func measure(_ samples: [Float]) -> [Float] {
        var levels: [Float] = []
        for sample in samples {
            energy += sample * sample
            count += 1
            if count == Self.samplesPerLevel {
                levels.append(Self.loudness(energy: energy, count: count))
                energy = 0
                count = 0
            }
        }
        return levels
    }

    /// The square root lifts quiet speech, closer to how loud it seems.
    static func loudness(energy: Float, count: Int) -> Float {
        min(1, ((energy / Float(count)).squareRoot() * 4).squareRoot())
    }
}

/// Notices a microphone that delivers only zeros. A working one always hears some noise.
struct SilenceDetector {
    /// Enough for a microphone that starts slowly.
    static let atStart = Recording.sampleRate * 7 / 10
    /// Some headsets send zeros between words.
    static let later = Recording.sampleRate * 3

    private(set) var hasHeardSound = false
    private var zeros = 0

    var isSilent: Bool { zeros >= (hasHeardSound ? Self.later : Self.atStart) }

    mutating func hear(_ samples: [Float]) {
        guard let last = samples.lastIndex(where: { $0 != 0 }) else {
            zeros += samples.count
            return
        }
        hasHeardSound = true
        zeros = samples.count - 1 - last
    }
}
