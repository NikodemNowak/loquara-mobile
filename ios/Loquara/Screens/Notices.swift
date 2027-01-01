import SwiftUI

/// What just happened, above the bar: an error, something thrown away, a language on its way.
struct Notices: View {
    @Environment(AppModel.self) private var app
    let state: DictationState

    var body: some View {
        // Goes by itself, the error does not.
        if state.restorableUntil != nil {
            Notice(text: localized("record_discarded")) {
                Button(localized("record_restore")) { app.recording.restore() }
            }
        } else if let error = state.error {
            ErrorNotice(error: error)
        } else if let ending = state.ending {
            PassingNotice(text: ending.message)
        } else if let deleted = app.deletedNote {
            Notice(text: localized("notes_deleted")) {
                Button(localized("common_undo")) { app.restoreDeletedNote() }
            }
            .task(id: deleted.id) {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { app.deletedNote = nil }
            }
        } else if state.hasRescued {
            PassingNotice(text: localized("record_rescued"))
        } else if state.isRescuing {
            Notice(text: localized("record_rescuing")) {}
        } else if app.recording.standsByUntil != nil {
            Notice(text: localized("standby_ios_active")) {
                Button(localized("standby_ios_end")) { app.recording.endStandby() }
            }
        } else if let preparing {
            VStack(alignment: .leading, spacing: 8) {
                Text(localized("languages_preparing")).font(Theme.captionFont)
                DownloadStatus(code: preparing)
            }
            .padding(.horizontal, Theme.margin)
        }
    }

    private var preparing: String? {
        #if DEBUG
            if Demo.shared != nil { return nil }
        #endif
        return app.settings.value.languages.first { app.packs.download(of: $0) != nil }
    }
}

private struct ErrorNotice: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let error: DictationError

    var body: some View {
        Notice(text: error.message) {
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
            IconButton(title: localized("common_close"), symbol: "xmark") { app.dictation.dismiss() }
        }
    }
}

/// Stays until the user has seen it.
private struct PassingNotice: View {
    @Environment(AppModel.self) private var app
    let text: String

    var body: some View {
        Notice(text: text) {
            IconButton(title: localized("common_close"), symbol: "xmark") { app.dictation.dismiss() }
        }
    }
}

private struct Notice<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: Theme.spacing) {
            Text(text)
                .font(Theme.captionFont)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
                .font(Theme.labelFont)
                .buttonStyle(PressedStyle())
                .frame(minHeight: Theme.minimumTarget)
        }
        .padding(.horizontal, Theme.margin)
        // A long one stands above the soft edge of the page.
        .padding(.top, 28)
        .background { BottomFade(height: 28).padding(.bottom, -Theme.spacing) }
        .transition(.opacity)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}
