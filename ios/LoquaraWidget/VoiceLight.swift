import SwiftUI

/// The light of a voice where nothing can move by itself: bright while Loquara hears somebody, a thin line
/// while it is quiet. The app sends only the change, and the system animates it.
struct VoiceLight: View {
    let isHeard: Bool
    var height: CGFloat = 5

    /// Warm to cool, like the voice in the app.
    static let colours = LinearGradient(
        stops: [
            .init(color: Color(red: 1, green: 0.55, blue: 0.36), location: 0.05),
            .init(color: Color(red: 1, green: 0.86, blue: 0.62), location: 0.3),
            .init(color: .white, location: 0.5),
            .init(color: Color(red: 0.6, green: 0.86, blue: 1), location: 0.7),
            .init(color: Color(red: 0.42, green: 0.52, blue: 1), location: 0.95),
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        Capsule()
            .fill(Self.colours)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .scaleEffect(x: isHeard ? 1 : 0.94, y: isHeard ? 1 : 0.35)
            .opacity(isHeard ? 1 : 0.4)
            .animation(.easeOut(duration: 0.4), value: isHeard)
            .accessibilityHidden(true)
    }
}
