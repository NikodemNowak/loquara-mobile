import SwiftUI

/// The voice as a line of light. It opens with a dictation, closes after it, and rests without drawing.
struct LiveWave: View {
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.displayScale) private var displayScale
    @State private var clock = FrameClock()
    @State private var motion = WaveMotion()

    /// Loudness from 0 to 1, newest last.
    let levels: [Float]
    let isOn: Bool
    /// The microphone is taken, so the line waits.
    var isPaused = false

    var body: some View {
        let frame = motion.frame(at: clock.now, level: levels.last ?? 0, isOn: isOn, isCalm: isCalm)
        Rectangle()
            .colorEffect(
                ShaderLibrary.liveWave(
                    .boundingRect,
                    .float(frame.time),
                    .float(frame.open),
                    .float2(92 * (isCalm ? 0.6 : 1), 5.7),
                    .float2(0.72, 420),
                    .float(displayScale),
                    .color(Theme.background),
                    .floatArray(frame.levels)
                )
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: [isOn, isPaused]) {
                if isOn && !isPaused { return await clock.run() }
                // Let it come to rest first.
                await clock.run(for: .seconds(1))
            }
    }
}
