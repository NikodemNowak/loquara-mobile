import Metal
import OSLog
import SwiftUI

/// The voice as a line of light. It opens with a dictation, closes after it, and rests without drawing.
struct LiveWave: View {
    /// The size of the line for a place.
    struct Size {
        /// How far a loud voice swings.
        let height: CGFloat
        /// Half the thickness of the line.
        let line: CGFloat
        /// Length of the wave as a part of the width, and at most in points.
        let reach: CGSize
        /// Points at both ends where the line fades.
        var fade: CGFloat = 0

        static let screen = Size(height: 92, line: 5.7, reach: CGSize(width: 0.72, height: 420))
        static let strip = Size(height: 25, line: 1.7, reach: CGSize(width: 0.405, height: 180), fade: 34)
    }

    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.displayScale) private var displayScale
    @State private var clock = FrameClock()
    @State private var motion = WaveMotion()

    /// Loudness from 0 to 1, newest last.
    let levels: [Float]
    let isOn: Bool
    /// The microphone is taken, so the line waits.
    var isPaused = false
    var size = Size.screen

    var body: some View {
        let frame = motion.frame(at: clock.now, level: levels.last ?? 0, isOn: isOn, isCalm: isCalm)
        Rectangle()
            .colorEffect(
                ShaderLibrary.liveWave(
                    .boundingRect,
                    .float(frame.time),
                    .float(frame.open),
                    .float3(size.height * (isCalm ? 0.6 : 1), size.line, size.fade),
                    .float2(size.reach),
                    .float(displayScale),
                    .color(Theme.background),
                    .floatArray(frame.levels)
                )
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: [isOn, isPaused]) {
                if isOn && !isPaused { return clock.run() }
                // Let it come to rest first.
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { clock.stop() }
            }
            .onDisappear { clock.stop() }
            // TEMPORARY
            .task(id: isOn) {
                try? await Task.sleep(for: .seconds(2))
                let names = MTLCreateSystemDefaultDevice()?.makeDefaultLibrary()?.functionNames ?? ["no library"]
                Logger.loquara.notice("WAVE on \(isOn), paused \(isPaused), \(motion.about, privacy: .public), clock \(clock.now), \(names, privacy: .public), levels \(levels.count)")
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { Logger.loquara.notice("WAVE size \(String(describing: $0), privacy: .public)") }
    }
}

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

    var about: String { "open \(open), time \(time), last \(last ?? -1)" }
    private static let count = 40
    private static let quietest: Float = 0.05

    private var last: TimeInterval?
    private var time = 0.0
    private var open = 0.0
    private var value: Float = 0
    private var smooth: Float = 0
    private var history: [(at: TimeInterval, level: Float)] = []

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
