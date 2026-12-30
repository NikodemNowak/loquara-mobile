import SwiftUI

struct NoteView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var isCopied = false
    @FocusState private var isEditing: Bool
    let id: Int64

    private var note: Note? { app.notes.notes.first { $0.id == id } }

    var body: some View {
        if let note {
            let edited = Binding(get: { text ?? note.text }, set: { save($0) })
            VStack(alignment: .leading) {
                NoteDetails(note: note)
                if !note.trace.bars.isEmpty {
                    VoiceBars(levels: note.trace.bars.map { Float($0) / 100 }).frame(height: 32)
                }
                TextEditor(text: edited)
                    .font(Theme.bodyFont)
                    .focused($isEditing)
                    .accessibilityLabel(localized("notes_ios_text"))
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isEditing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(localized("record_finish")) { isEditing = false }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    copyButton(note)
                    Spacer()
                    ShareLink(localized("common_share"), item: note.text)
                    Spacer()
                    Button(localized("common_delete"), systemImage: "trash", role: .destructive) {
                        app.delete(note)
                        dismiss()
                    }
                }
            }
        }
    }

    private func copyButton(_ note: Note) -> some View {
        Button(
            localized(isCopied ? "notes_copied" : "common_copy"),
            systemImage: isCopied ? "checkmark" : "doc.on.doc"
        ) {
            UIPasteboard.general.string = note.text
            isCopied = true
        }
        .task(id: isCopied) {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { isCopied = false }
        }
    }

    /// An emptied note keeps its last text; deleting has its own button.
    private func save(_ edited: String) {
        text = edited
        if !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { app.notes.setText(edited, of: id) }
    }
}
