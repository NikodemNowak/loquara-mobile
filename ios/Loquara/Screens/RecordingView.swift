import SwiftUI

struct RecordingView: View {
    private static let visibleLevels = 40

    @Environment(AppModel.self) private var app

    var body: some View {
        let state = app.dictation.state
        VStack(spacing: 2 * Theme.spacing) {
            Spacer()
            Text(localized(state.phase == .recording ? "record_listening" : "record_transcribing"))
                .font(Theme.titleFont)
                .accessibilityAddTraits(.isHeader)
            if state.phase == .recording {
                if let startedAt = state.startedAt {
                    Text(startedAt, style: .timer).font(Theme.timerFont)
                }
                VoiceBars(levels: levels, color: Theme.recording).frame(height: 64)
                if app.recording.startedFromKeyboard {
                    Text(localized("keyboard_ios_return")).font(Theme.headlineFont)
                }
                LanguageMenu()
            }
            Spacer()
            HStack(spacing: Theme.spacing) {
                if state.phase == .recording {
                    Button(localized("record_discard"), role: .cancel) { app.recording.discard() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                RecordControl(phase: state.phase) { app.recording.finish() }
            }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .accessibilityAddTraits(.isModal)
    }

    private var levels: [Float] {
        let recent = app.dictation.levels.suffix(Self.visibleLevels)
        return Array(repeating: 0, count: Self.visibleLevels - recent.count) + recent
    }
}
