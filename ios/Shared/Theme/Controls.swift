import SwiftUI

/// The round button that starts and finishes dictation, everywhere: a microphone, then a check mark.
struct DictateButton: View {
    let phase: DictationPhase
    var size: CGFloat = 72
    /// Grey, while a white action stands beside it.
    var isQuiet = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(isQuiet ? Theme.cardButton : Theme.text)
                .overlay {
                    Image(systemName: phase == .idle ? "mic.fill" : "checkmark")
                        .font(.system(size: size * 0.39, weight: .semibold))
                        .foregroundStyle(isQuiet ? Theme.text : Theme.background)
                        .contentTransition(.symbolEffect(.replace.downUp))
                }
                .frame(width: size, height: size)
        }
        .buttonStyle(PressedStyle(scale: 0.92))
        .animation(.snappy(duration: 0.25), value: phase)
        .opacity(phase == .transcribing ? 0.4 : 1)
        .disabled(phase == .transcribing)
        .accessibilityLabel(title)
    }

    private var title: String {
        switch phase {
        case .idle: localized("record_start")
        case .recording: localized("record_finish")
        case .transcribing: localized("record_transcribing")
        }
    }
}

/// Lets a page fade out behind the controls at the bottom of the screen.
struct BottomFade: View {
    /// How tall the soft edge is. The rest is solid.
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Theme.background.opacity(0), Theme.background],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
            Theme.background
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

/// Answers a finger at once, without any other decoration.
struct PressedStyle: ButtonStyle {
    var scale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed && scale == 1 ? 0.5 : 1)
            .animation(configuration.isPressed ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// The main action of a page, or a quieter one next to it.
struct CapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var isMain = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.labelFont)
            .multilineTextAlignment(.center)
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .padding(.horizontal, 20)
            .frame(maxWidth: isMain ? .infinity : nil, minHeight: isMain ? 54 : Theme.minimumTarget)
            .background(isMain ? Theme.text : Theme.fill, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
    }
}
