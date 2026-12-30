import CoreTransferable
import SwiftUI

struct SettingsView: View {
    private static let repository = URL(string: "https://github.com/NikodemNowak/loquara-mobile")!
    private static let documents = repository.appending(path: "blob/main")

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingDeletion = false

    var body: some View {
        List {
            Section {
                NavigationLink(localized("languages_title"), value: Screen.languages)
                NavigationLink(localized("vocabulary_title"), value: Screen.vocabulary)
                NavigationLink(localized("anywhere_title"), value: Screen.anywhere)
            }
            Section {
                Toggle(localized("settings_copy"), isOn: copiesNotes)
            } footer: {
                Text(localized("settings_copy_body"))
            }
            Section {
                Button(localized("settings_app_language")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
            }
            notesSection
            Section {
                Link(localized("settings_source"), destination: Self.repository)
                Link(localized("settings_licenses"), destination: Self.documents.appending(path: "THIRD_PARTY.md"))
            } footer: {
                Text(localized("settings_version", version))
            }
            Section(localized("settings_privacy")) {
                Text(localized("settings_privacy_body"))
                Link(
                    localized("settings_privacy_policy"),
                    destination: Self.documents.appending(path: "PRIVACY.md")
                )
            }
        }
        .navigationTitle(localized("settings_title"))
    }

    private var notesSection: some View {
        Section(localized("notes_title")) {
            ShareLink(item: NotesExport(notes: app.notes.notes), preview: SharePreview(localized("notes_title"))) {
                Text(localized("settings_export"))
            }
            Button(localized("settings_delete_all"), role: .destructive) { isConfirmingDeletion = true }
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
    }

    private var copiesNotes: Binding<Bool> {
        Binding(
            get: { app.settings.value.copyNotes },
            set: { copies in app.settings.update { $0.with(\.copyNotes, copies) } }
        )
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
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
