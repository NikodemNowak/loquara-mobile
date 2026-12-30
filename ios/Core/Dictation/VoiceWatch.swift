import Foundation

/// Tells whether somebody speaks, calmly enough for a Live Activity: at most one change a second.
struct VoiceWatch {
    private static let loudness: Float = 0.24
    private static let pause: TimeInterval = 1.5
    private static let calm: TimeInterval = 1

    private(set) var isHeard = false
    private var heardAt = Date.distantPast
    private var changedAt = Date.distantPast

    /// `levels` of the running recording, newest last. True when `isHeard` is different now.
    mutating func hasChanged(_ levels: [Float], now: Date) -> Bool {
        if levels.suffix(3).contains(where: { $0 > Self.loudness }) { heardAt = now }
        let isHeardNow = now.timeIntervalSince(heardAt) < Self.pause
        guard isHeardNow != isHeard, now.timeIntervalSince(changedAt) >= Self.calm else { return false }
        isHeard = isHeardNow
        changedAt = now
        return true
    }
}
