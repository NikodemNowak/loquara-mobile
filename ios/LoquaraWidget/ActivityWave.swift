import SwiftUI

/// The voice as light, drawn beforehand by tools/live_activity.py. It moves on the system's clock, without
/// updates from the app, so it tells that Loquara listens but not how loud it is.
struct ActivityWave: View {
    enum Size: String {
        /// As wide as the Lock Screen card.
        case wave
        /// For the Dynamic Island at rest.
        case spark

        /// More of them move more smoothly, but each needs a clock.
        var frames: Int { self == .wave ? 48 : 32 }
        /// The most beautiful one, for places where nothing may move.
        var still: Int { self == .wave ? 8 : 9 }
    }

    /// Trial: "wave 1 10000 1" is set, step between frames, radius, step of the small one.
    static var trial: (set: String, step: Int, radius: CGFloat, spark: Int) {
        let words = (SharedState.group.defaults.string(forKey: "waveTrial") ?? "wave 1 10000 1").split(separator: " ")
        return (String(words[0]), Int(words[1])!, CGFloat(Int(words[2])!), Int(words[3])!)
    }

    private var step: Int { size == .wave ? Self.trial.step : Self.trial.spark }

    enum Motion {
        case speaking, calm, flat
    }

    /// Both sines in the frames come round after this long.
    static let loop = 2.4

    @Environment(\.accessibilityReduceMotion) private var isReduced
    @Environment(\.isLuminanceReduced) private var isDimmed
    @Environment(\.redactionReasons) private var redaction

    let size: Size
    let motion: Motion

    var body: some View {
        Group {
            if motion == .flat {
                picture("flat")
            } else if let moving {
                moving
            } else {
                picture(String(size.still))
            }
        }
        .scaleEffect(y: motion == .calm ? 0.35 : 1)
        .opacity(motion == .speaking ? 1 : 0.7)
        .accessibilityHidden(true)
    }

    private var moving: AnyView? {
        #if MOVING_WAVE
            guard step > 0, !isReduced, !isDimmed, !redaction.contains(.placeholder), let clock = ClockHand(period: Self.loop)
            else { return nil }
            return AnyView(
                ZStack {
                    ForEach(0..<size.frames / step, id: \.self) { frame in
                        picture(String(frame * step)).mask { clock.window(frame, of: size.frames / step) }
                    }
                }
            )
        #else
            return nil
        #endif
    }

    private func picture(_ name: String) -> some View {
        Image("\(size == .wave ? Self.trial.set : "spark")-\(name)").resizable()
    }
}
