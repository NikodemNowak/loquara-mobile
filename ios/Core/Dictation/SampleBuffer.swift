import Foundation

/// Collects samples from the audio thread, up to a length limit.
final class SampleBuffer: @unchecked Sendable {
    static let maxSamples = Dictation.sampleRate * 60 * 10

    struct Outcome {
        /// Set once enough new samples have come, at most about 16 times a second.
        var level: Float?
        var isFull = false
    }

    private static let samplesPerLevel = 1024

    private let limit: Int
    private let lock = NSLock()
    private var samples: [Float] = []
    private var measured = 0

    init(limit: Int = SampleBuffer.maxSamples) {
        self.limit = limit
    }

    func append(_ new: UnsafeBufferPointer<Float>) -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        samples.append(contentsOf: new.prefix(limit - samples.count))
        var outcome = Outcome(isFull: samples.count >= limit)
        if samples.count - measured >= Self.samplesPerLevel {
            outcome.level = Self.loudness(samples[measured...])
            measured = samples.count
        }
        return outcome
    }

    /// Returns what was recorded and starts over.
    func drain() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let recorded = samples
        samples = []
        measured = 0
        return recorded
    }

    /// From 0 (silence) to 1. The square root lifts quiet speech, closer to how loud it seems.
    static func loudness(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return min(1, ((energy / Float(samples.count)).squareRoot() * 4).squareRoot())
    }
}
