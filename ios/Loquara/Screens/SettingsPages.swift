import CoreTransferable
import SwiftUI

/// The notes as a whole: take them out or delete them.
struct NotesPage: View {
    @Environment(AppModel.self) private var app
    @State private var isConfirmingDeletion = false

    var body: some View {
        Page(title: localized("notes_title")) {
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
        .buttonStyle(PressedStyle())
    }
}

struct PrivacyPage: View {
    private static let policy = URL(string: "https://loquara.app/privacy/")!

    var body: some View {
        Page(title: localized("settings_privacy")) {
            Text(localized("settings_privacy_body"))
                .font(Theme.bodyFont)
                .padding(.bottom, 16)
            Link(destination: Self.policy) { Row(title: localized("settings_privacy_policy"), sign: .forward) }
        }
        .buttonStyle(PressedStyle())
    }
}

struct AboutPage: View {
    private static let repository = URL(string: "https://github.com/NikodemNowak/loquara-mobile")!
    private static let licenses = repository.appending(path: "blob/main/THIRD_PARTY.md")

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    @Environment(AppModel.self) private var app

    var body: some View {
        Page(title: localized("settings_about")) {
            Caption(localized("settings_version", Self.version)).padding(.bottom, 16)
            Button {
                app.introduction.restart()
            } label: {
                Row(title: localized("settings_introduction"), sign: .page)
            }
            Link(destination: Self.repository) { Row(title: localized("settings_source"), sign: .forward) }
            Link(destination: Self.licenses) { Row(title: localized("settings_licenses"), sign: .forward) }
            ShareLink(item: Report(), preview: SharePreview("Loquara")) {
                Row(title: localized("settings_ios_diary"), detail: localized("settings_ios_diary_body"))
            }
        }
        .buttonStyle(PressedStyle())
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
