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

/// How loud a running recording is, and how loud it was from its beginning. However long it gets, this stays
/// as small as that of a few minutes.
struct LevelHistory {
    static let mostLevels = 4096
    /// As many as any wave can show.
    private static let mostRecent = 300

    /// The newest levels, newest last.
    private(set) var recent: [Float] = []
    /// From the beginning. Each is the loudest of so many levels, ...
    private(set) var all: [Float] = []
    private var step = 1
    /// ... and the last one still lacks some.
    private var missing = 0

    mutating func add(_ levels: [Float]) {
        recent += levels
        if recent.count > 2 * Self.mostRecent { recent.removeFirst(recent.count - Self.mostRecent) }
        for level in levels { add(level) }
    }

    private mutating func add(_ level: Float) {
        if missing > 0 {
            missing -= 1
            all[all.count - 1] = max(all[all.count - 1], level)
            return
        }
        if all.count == Self.mostLevels {
            all = stride(from: 0, to: all.count, by: 2).map { max(all[$0], all[$0 + 1]) }
            step *= 2
        }
        all.append(level)
        missing = step - 1
    }
}
