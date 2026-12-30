import SwiftUI

/// The round button that starts and finishes dictation, everywhere: a microphone, then a check mark.
struct DictateButton: View {
    let phase: DictationPhase
    var size: CGFloat = 72
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Theme.text)
                .overlay {
                    Image(systemName: phase == .idle ? "mic.fill" : "checkmark")
                        .font(.system(size: size * 0.38, weight: .medium))
                        .foregroundStyle(Theme.background)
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
            .foregroundStyle(isMain ? Theme.background : Theme.text)
            .padding(.horizontal, 20)
            .frame(maxWidth: isMain ? .infinity : nil, minHeight: isMain ? 54 : Theme.minimumTarget)
            .background(isMain ? Theme.text : Theme.fill, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
    }
}
