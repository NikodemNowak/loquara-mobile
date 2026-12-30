import SwiftUI

/// Notes, newest first, kept apart by nothing but space.
struct NoteList: View {
    @Environment(AppModel.self) private var app
    let notes: [Note]
    let query: String
    /// The newest words stand above, behind a thin line.
    let isBelowWords: Bool

    var body: some View {
        if !notes.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isBelowWords {
                    Theme.line.frame(height: 1).padding(.top, 18).padding(.bottom, 8)
                }
                ForEach(notes) { NoteRow(note: $0) }
            }
            .padding(.top, isBelowWords ? 0 : -16)
        } else if !query.isEmpty {
            Text(localized("notes_no_results", query))
                .font(Theme.noteFont)
                .foregroundStyle(Theme.secondaryText)
        } else if app.notes.notes.isEmpty {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                Text(localized("notes_empty_title")).font(Theme.titleFont)
                Text(localized("notes_empty_body"))
                    .font(Theme.bodyFont)
                    .foregroundStyle(Theme.secondaryText)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct NoteRow: View {
    let note: Note

    var body: some View {
        NavigationLink(value: Screen.note(note.id)) {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.text)
                    .font(Theme.noteFont)
                    .lineSpacing(3)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Text(when)
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PressedStyle())
        .accessibilityElement(children: .combine)
        .contextMenu { NoteActions(note: note) }
    }

    /// The time for today, the day for the rest.
    private var when: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(note.createdAt) { return note.createdAt.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(note.createdAt) { return localized("notes_yesterday") }
        let isThisYear = calendar.isDate(note.createdAt, equalTo: .now, toGranularity: .year)
        let day = Date.FormatStyle.dateTime.day().month(.wide)
        return note.createdAt.formatted(isThisYear ? day : day.year())
    }
}

/// What can be done with a note without opening it.
struct NoteActions: View {
    @Environment(AppModel.self) private var app
    let note: Note

    var body: some View {
        Button(localized("common_copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = note.text }
        ShareLink(localized("common_share"), item: note.text)
        Button(localized("common_delete"), systemImage: "trash", role: .destructive) { app.delete(note) }
    }
}

extension [Note] {
    /// The notes with all words of `query`, in the same order.
    func matching(_ query: String) -> [Note] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? self : filter { note in words.allSatisfy { note.text.localizedStandardContains($0) } }
    }
}
