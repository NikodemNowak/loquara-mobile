import SwiftUI

struct NotesView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""

    var body: some View {
        let days = app.notes.notes.byDay(query: query)
        List {
            ForEach(days) { day in
                Section(Self.title(of: day.date)) {
                    ForEach(day.notes) { NoteRow(note: $0) }
                }
            }
        }
        .overlay {
            if app.notes.notes.isEmpty {
                ContentUnavailableView(
                    localized("notes_empty_title"),
                    systemImage: "mic",
                    description: Text(localized("notes_empty_body"))
                )
            } else if days.isEmpty {
                ContentUnavailableView(localized("notes_no_results", query), systemImage: "magnifyingglass")
            }
        }
        .navigationTitle(localized("notes_title"))
        .searchable(text: $query, prompt: localized("notes_search"))
        .toolbar {
            NavigationLink(value: Screen.settings) {
                Label(localized("settings_title"), systemImage: "gearshape")
            }
        }
        .safeAreaInset(edge: .bottom) { DictateBar() }
    }

    private static func title(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return localized("notes_today") }
        if Calendar.current.isDateInYesterday(day) { return localized("notes_yesterday") }
        return day.formatted(date: .long, time: .omitted)
    }
}

private struct NoteRow: View {
    @Environment(AppModel.self) private var app
    let note: Note

    var body: some View {
        NavigationLink(value: Screen.note(note.id)) {
            VStack(alignment: .leading, spacing: 4) {
                Text(note.text)
                    .font(Theme.bodyFont)
                    .lineLimit(3)
                NoteDetails(note: note)
            }
        }
        .accessibilityElement(children: .combine)
        .swipeActions { deleteButton }
        .contextMenu {
            Button(localized("common_copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = note.text }
            ShareLink(localized("common_share"), item: note.text)
            deleteButton
        }
    }

    private var deleteButton: some View {
        Button(localized("common_delete"), systemImage: "trash", role: .destructive) { app.delete(note) }
    }
}

/// When, how long and in which language.
struct NoteDetails: View {
    @Environment(AppModel.self) private var app
    let note: Note

    var body: some View {
        HStack {
            Text(note.createdAt, format: .dateTime.hour().minute())
            if note.duration > 0 {
                Text(Duration.seconds(note.duration), format: .time(pattern: .minuteSecond))
            }
            if let language = app.packs.catalogue.language(note.language) {
                Text(language.displayName())
            }
        }
        .font(Theme.captionFont)
        .foregroundStyle(Theme.secondaryText)
    }
}
