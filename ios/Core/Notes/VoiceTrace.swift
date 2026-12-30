import Foundation

/// The loudness of a recording as a few bars from 0 to 100.
struct VoiceTrace: Hashable {
    static let barCount = 32
    static let empty = VoiceTrace(bars: [])

    let bars: [UInt8]
}

extension VoiceTrace {
    /// Summarizes `levels`, scaled so that the loudest moment reaches the top.
    init(levels: [Float]) {
        guard let loudest = levels.max(), loudest > 0 else {
            self = .empty
            return
        }
        self.init(
            bars: (0..<Self.barCount).map { bar in
                let from = bar * levels.count / Self.barCount
                let to = max(from + 1, (bar + 1) * levels.count / Self.barCount)
                let peak = levels[from..<to].max() ?? 0
                return UInt8(peak / loudest * 100)
            }
        )
    }
}
