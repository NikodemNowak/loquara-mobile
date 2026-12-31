import Foundation

/// Turns loudness that comes in steps into something with weight: quick to rise, slow to fall.
@MainActor
final class WaveMotion {
    struct Frame {
        let time: Double
        /// From 0 (nothing) to 1 (the whole line).
        let open: Double
        /// The last second, newest first.
        let levels: [Float]
    }

    private static let count = 40
    private static let quietest: Float = 0.05

    private var last: TimeInterval?
    private var time = 0.0
    private var open = 0.0
    private var value: Float = 0
    private var smooth: Float = 0
    private var history: [(at: TimeInterval, level: Float)] = []

    /// Runs the clock until the line is closed. That takes longer when the phone is busy and misses frames.
    func comeToRest(_ clock: FrameClock) async {
        for _ in 0..<5 where !Task.isCancelled {
            await clock.run(for: .seconds(1))
            if open == 0 { return }
        }
    }

    func frame(at now: TimeInterval, level: Float, isOn: Bool, isCalm: Bool) -> Frame {
        // After a rest it goes on where it stopped.
        let passed = min(max(0, now - (last ?? now)), 0.1)
        last = now
        time += passed * (isCalm ? 0.35 : 1)
        open = min(1, max(0, open + (isOn ? passed / 0.6 : -passed / 0.7)))

        let target = isOn ? Self.shown(level) : 0
        value += (target - value) * Self.share(target > value ? 14 : 4.3, passed)
        smooth += (value - smooth) * Self.share(24, passed)
        if passed > 0 { history.append((now, max(Self.quietest, smooth))) }
        history.removeAll { $0.at < now - 1.2 }
        return Frame(time: time, open: Self.eased(open), levels: recent(now))
    }

    /// Leaves out the noise of a quiet room.
    static func shown(_ level: Float) -> Float {
        min(1.1, max(0, level - 0.1) * 1.6)
    }

    private static func share(_ speed: Double, _ passed: TimeInterval) -> Float {
        Float(1 - exp(-speed * passed))
    }

    private static func eased(_ part: Double) -> Double {
        part < 0.5 ? 4 * part * part * part : 1 - pow(2 - 2 * part, 3) / 2
    }

    private func recent(_ now: TimeInterval) -> [Float] {
        var index = history.count - 1
        return (0..<Self.count).map { step in
            let wanted = now - Double(step) / Double(Self.count - 1)
            while index > 0, history[index].at > wanted { index -= 1 }
            guard index >= 0, history[index].at <= wanted else { return Self.quietest }
            guard index + 1 < history.count else { return history[index].level }
            let (before, after) = (history[index], history[index + 1])
            let part = Float((wanted - before.at) / (after.at - before.at))
            return before.level + (after.level - before.level) * part
        }
    }
}
