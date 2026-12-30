import SwiftUI

/// The bottom of the notes: what just happened, the language and the button to dictate.
struct DictateBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: Theme.spacing) {
            message
            LanguageMenu()
            RecordControl(phase: app.dictation.state.phase) { app.recording.toggle() }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder private var message: some View {
        if let error = app.dictation.state.error {
            ErrorMessage(error: error)
        } else if let deleted = app.deletedNote {
            MessageBar(text: localized("notes_deleted")) {
                Button(localized("common_undo")) { app.restoreDeletedNote() }
            }
            .task(id: deleted.id) {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { app.deletedNote = nil }
            }
        } else if let preparing = app.settings.value.languages.first(where: { app.packs.download(of: $0) != nil }) {
            VStack {
                Text(localized("languages_preparing")).font(Theme.captionFont)
                DownloadStatus(code: preparing)
            }
        }
    }
}

private struct ErrorMessage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let error: DictationError

    var body: some View {
        MessageBar(text: text) {
            switch error {
            case .microphoneDenied:
                Button(localized("common_open_settings")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
            case .noLanguage:
                Button(localized("languages_title")) { app.path = [.settings, .languages] }
            default:
                EmptyView()
            }
            Button(localized("common_close"), systemImage: "xmark") { app.dictation.dismissError() }
                .labelStyle(.iconOnly)
        }
    }

    private var text: String {
        error == .noLanguage && !app.packs.downloads.isEmpty ? localized("languages_preparing") : error.message
    }
}

private struct MessageBar<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Text(text)
                .font(Theme.captionFont)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(12)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.cornerRadius))
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
