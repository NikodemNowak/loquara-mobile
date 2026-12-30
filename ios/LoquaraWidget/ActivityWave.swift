import SwiftUI

/// The voice as light, drawn beforehand by tools/live_activity.py. It moves on the system's clock, without
/// updates from the app, so it tells that Loquara listens but not how loud it is.
struct ActivityWave: View {
    enum Size: String {
        /// As wide as the Lock Screen card.
        case wave
        /// For the Dynamic Island at rest.
        case spark

        /// More of them move more smoothly, but the system refuses a Lock Screen card that weighs too much: on
        /// iOS 27 it took 48 pictures of one pixel a point (1.7 MB) and not 24 of two.
        var frames: Int { self == .wave ? 40 : 32 }
        /// The most beautiful one, for places where nothing may move.
        var still: Int { self == .wave ? 7 : 9 }
    }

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
            guard !isReduced, !isDimmed, !redaction.contains(.placeholder), let clock = ClockHand(period: Self.loop)
            else { return nil }
            return AnyView(
                ZStack {
                    ForEach(0..<size.frames, id: \.self) { frame in
                        picture(String(frame)).mask { clock.window(frame, of: size.frames) }
                    }
                }
            )
        #else
            return nil
        #endif
    }

    private func picture(_ name: String) -> some View {
        Image("\(size.rawValue)-\(name)").resizable()
    }
}
