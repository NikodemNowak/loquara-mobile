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
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: Theme.spacing) {
                    NoteDetails(note: note)
                    VoiceTraceView(trace: note.trace)
                }
                .padding(.horizontal, Theme.margin)
                TextEditor(text: edited)
                    .font(Theme.editorFont)
                    .lineSpacing(5)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.horizontal, Theme.margin - 5, for: .scrollContent)
                    .focused($isEditing)
                    .accessibilityLabel(localized("notes_ios_text"))
            }
            .padding(.top, 12)
            .frame(maxWidth: Theme.readableWidth)
            .frame(maxWidth: .infinity)
            .background(Theme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { if !isEditing { actions(note) } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isEditing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(localized("record_finish")) { isEditing = false }
                    }
                }
            }
        }
    }

    private func actions(_ note: Note) -> some View {
        HStack {
            Button(localized(isCopied ? "notes_copied" : "common_copy")) {
                UIPasteboard.general.string = note.text
                isCopied = true
            }
            .task(id: isCopied) {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { isCopied = false }
            }
            Spacer()
            ShareLink(item: note.text) { Text(localized("common_share")) }
            Spacer()
            Button(localized("common_delete")) {
                app.delete(note)
                dismiss()
            }
        }
        .font(Theme.labelFont)
        .buttonStyle(NoteActionStyle())
        .padding(.horizontal, Theme.margin)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.readableWidth)
        .background(Theme.background)
    }

    /// An emptied note keeps its last text; deleting has its own button.
    private func save(_ edited: String) {
        text = edited
        if !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { app.notes.setText(edited, of: id) }
    }
}

private struct NoteActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.text)
            .frame(minWidth: Theme.minimumTarget, minHeight: Theme.minimumTarget)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// When, how long and in which language.
private struct NoteDetails: View {
    @Environment(AppModel.self) private var app
    let note: Note

    var body: some View {
        Caption(parts.joined(separator: "   "))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var parts: [String] {
        var parts = [note.createdAt.formatted(.dateTime.day().month(.wide).hour().minute())]
        if note.duration > 0 { parts.append(Duration.seconds(note.duration).formatted(.time(pattern: .minuteSecond))) }
        if let language = app.packs.catalogue.language(note.language) { parts.append(language.displayName()) }
        return parts
    }
}

/// How the voice went, as a quiet row of strokes.
private struct VoiceTraceView: View {
    let trace: VoiceTrace

    var body: some View {
        if !trace.bars.isEmpty {
            Canvas { context, size in
                let step = size.width / CGFloat(trace.bars.count)
                for (index, bar) in trace.bars.enumerated() {
                    let height = max(2, size.height * CGFloat(bar) / 100)
                    let frame = CGRect(
                        x: CGFloat(index) * step,
                        y: (size.height - height) / 2,
                        width: step * 0.45,
                        height: height
                    )
                    context.fill(Path(roundedRect: frame, cornerRadius: step), with: .color(Theme.secondaryText))
                }
            }
            .frame(width: 96, height: 24)
            .accessibilityHidden(true)
        }
    }
}
