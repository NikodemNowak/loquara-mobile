// WidgetKit turns the hands of its own clock widgets with an effect that is not in the public SDK, so App
// Review may refuse it. Only builds with LOQUARA_FLAGS=MOVING_WAVE contain this file; others show a still wave.
//
// The idea of a flipbook behind turning windows, and how to reach the effect, come from Omi
// (https://github.com/BasedHardware/omi, MIT, see THIRD_PARTY.md).
#if MOVING_WAVE
    import SwiftUI
    import WidgetKit

    /// Shows the frames of a loop one after another, turned by the system even on a locked phone.
    struct ClockHand {
        /// The windows ride on a circle so large that they cross the picture upright and at once.
        private static let radius = ActivityWave.trial.radius

        private let turn: any ViewModifier

        /// Nil where the effect is missing. Before iOS 18 nobody has seen it work in a Live Activity.
        init?(period: Double) {
            guard #available(iOS 18, *),
                let type = _typeByName("9WidgetKit24_ClockHandRotationEffectV") as? any (ViewModifier & Decodable).Type
            else { return nil }
            // A day is a whole number of loops, so in GMT no loop is cut at midnight.
            let hand: [String: Any] = [
                "period": period,
                "timeZone": ["identifier": "GMT"],
                "anchor": [0.5, 0.5],
                "honorIdealizedDate": false,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: hand),
                let turn = try? JSONDecoder().decode(type, from: data)
            else { return nil }
            self.turn = turn
        }

        /// A mask that uncovers what is behind it only during its part of the loop.
        func window(_ index: Int, of count: Int) -> some View {
            // A little wider than its part, so that nothing flickers between two windows.
            let width = 2 * Self.radius * tan(.pi / CGFloat(count)) * 1.02
            let hand = Rectangle()
                .frame(width: width, height: 400)
                .offset(y: -Self.radius)
                .rotationEffect(.degrees(-360 * (Double(index) + 0.5) / Double(count)))
            return Self.turning(hand, turn).offset(y: Self.radius)
        }

        private static func turning(_ hand: some View, _ turn: some ViewModifier) -> AnyView {
            AnyView(hand.modifier(turn))
        }
    }
#endif
