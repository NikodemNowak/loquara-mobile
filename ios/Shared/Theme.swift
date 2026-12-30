import SwiftUI

/// The look of the app, the keyboard and the Live Activity. Screens use only these names.
enum Theme {
    static let background = Color(uiColor: .systemBackground)
    static let surface = Color(uiColor: .secondarySystemBackground)
    static let key = Color(uiColor: .tertiarySystemFill)
    static let text = Color.primary
    static let secondaryText = Color.secondary
    static let accent = Color.accentColor
    static let recording = Color.red
    static let warning = Color.orange

    static let titleFont = Font.largeTitle.bold()
    static let headlineFont = Font.headline
    static let bodyFont = Font.body
    static let captionFont = Font.caption
    static let timerFont = Font.system(.largeTitle, design: .rounded).monospacedDigit()

    static let spacing: CGFloat = 16
    static let cornerRadius: CGFloat = 12
    static let minimumTarget: CGFloat = 44
}

/// The button that starts and finishes dictation, everywhere.
struct RecordControl: View {
    let phase: DictationPhase
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if phase == .transcribing {
                    ProgressView()
                } else {
                    Image(systemName: phase == .recording ? "checkmark" : "mic.fill")
                }
                Text(title)
            }
            .font(Theme.headlineFont)
            .frame(minWidth: 140, minHeight: Theme.minimumTarget)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(phase == .recording ? Theme.recording : Theme.accent)
        .disabled(phase == .transcribing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }

    private var title: String {
        switch phase {
        case .idle: localized("record_start")
        case .recording: localized("record_finish")
        case .transcribing: localized("record_transcribing")
        }
    }
}

/// Loudness as bars, from 0 to 1.
struct VoiceBars: View {
    let levels: [Float]
    var color = Theme.accent

    var body: some View {
        GeometryReader { area in
            HStack(spacing: 2) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(height: max(2, area.size.height * CGFloat(levels[index])))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}
