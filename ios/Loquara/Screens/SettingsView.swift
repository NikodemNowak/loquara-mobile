import CoreTransferable
import SwiftUI

struct SettingsView: View {
    private static let repository = URL(string: "https://github.com/NikodemNowak/loquara-mobile")!
    private static let documents = repository.appending(path: "blob/main")
    private static let privacy = URL(string: "https://loquara.app/privacy/")!
    private static let standbyMinutes = [0, 2, 5, 15, 30]

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingDeletion = false

    var body: some View {
        Page(title: localized("settings_title")) {
            dictation
            GroupTitle("settings_other_apps")
            link(.anywhere, localized("anywhere_title"))
            ChoiceRow(
                title: localized("standby_ios_title"),
                detail: localized("standby_ios_body"),
                choices: Self.standbyMinutes,
                name: { $0 == 0 ? localized("standby_ios_off") : localized("standby_ios_minutes", String($0)) },
                chosen: binding(\.standbyMinutes)
            )
            notes
            GroupTitle("settings_privacy")
            Text(localized("settings_privacy_body"))
                .font(Theme.bodyFont)
                .padding(.vertical, 8)
            about
        }
        .buttonStyle(PressedStyle())
    }

    @ViewBuilder private var dictation: some View {
        SwitchRow(
            title: localized("settings_copy"),
            detail: localized("settings_copy_body"),
            isOn: binding(\.copyNotes)
        )
        link(.languages, localized("languages_title"), languages)
        link(.vocabulary, localized("vocabulary_title"), String(app.settings.value.vocabulary.count))
        ChoiceRow(
            title: localized("microphone_title"),
            detail: localized("microphone_body"),
            choices: MicrophoneChoice.allCases,
            name: \.title,
            chosen: binding(\.microphone)
        )
    }

    @ViewBuilder private var notes: some View {
        GroupTitle("notes_title")
        Group {
            ShareLink(item: NotesExport(notes: app.notes.notes), preview: SharePreview(localized("notes_title"))) {
                Row(title: localized("settings_export"))
            }
            Button {
                isConfirmingDeletion = true
            } label: {
                Row(title: localized("settings_delete_all"))
            }
            .confirmationDialog(
                localized("settings_delete_all_confirm"),
                isPresented: $isConfirmingDeletion,
                titleVisibility: .visible
            ) {
                Button(localized("common_delete"), role: .destructive) { app.deleteAllNotes() }
                Button(localized("common_cancel"), role: .cancel) {}
            }
        }
        .disabled(app.notes.notes.isEmpty)
        .opacity(app.notes.notes.isEmpty ? 0.4 : 1)
    }

    @ViewBuilder private var about: some View {
        Link(destination: Self.privacy) { Row(title: localized("settings_privacy_policy")) }
        Button {
            openURL(URL(string: UIApplication.openSettingsURLString)!)
        } label: {
            Row(title: localized("settings_app_language")) { Text(appLanguage) }
        }
        .padding(.top, 32)
        Link(destination: Self.repository) { Row(title: localized("settings_source")) }
        web("settings_licenses", "THIRD_PARTY.md")
        Button {
            app.introduction.restart()
        } label: {
            Row(title: localized("settings_introduction"))
        }
        ShareLink(item: Report(), preview: SharePreview("Loquara")) {
            Row(title: localized("settings_ios_diary"), detail: localized("settings_ios_diary_body"))
        }
        Caption(localized("settings_version", version)).padding(.top, 20)
    }

    private func link(_ screen: Screen, _ title: String, _ value: String = "") -> some View {
        NavigationLink(value: screen) {
            Row(title: title) { Text(value).lineLimit(1) }
        }
    }

    private func web(_ title: String, _ document: String) -> some View {
        Link(destination: Self.documents.appending(path: document)) { Row(title: localized(title)) }
    }

    private func binding<Value>(_ property: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(
            get: { app.settings.value[keyPath: property] },
            set: { value in app.settings.update { $0.with(property, value) } }
        )
    }

    private var languages: String {
        app.settings.value.languages
            .compactMap { app.packs.catalogue.language($0)?.displayName() }
            .joined(separator: ", ")
    }

    private var appLanguage: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Language(code: code, tag: code, pack: "").nativeName
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// Written only when the user shares it.
private struct Report: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { _ in
            let file = URL.temporaryDirectory.appending(path: "Loquara.txt")
            try Diary.text().write(to: file, atomically: true, encoding: .utf8)
            return SentTransferredFile(file)
        }
    }
}

/// The notes as a Markdown file, written only when the user shares it.
private struct NotesExport: Transferable {
    let notes: [Note]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { export in
            let file = URL.temporaryDirectory.appending(path: "Loquara.md")
            try export.notes.toMarkdown().write(to: file, atomically: true, encoding: .utf8)
            return SentTransferredFile(file)
        }
    }
}
