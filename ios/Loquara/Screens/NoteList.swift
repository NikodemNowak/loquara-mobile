import SwiftUI

/// Notes, newest first, kept apart by nothing but space.
struct NoteList: View {
    @Environment(AppModel.self) private var app
    let notes: [Note]
    let query: String
    /// The newest words stand above, behind a thin line.
    let isBelowWords: Bool
    /// The note whose delete button is showing.
    @State private var swiped: Int64?

    var body: some View {
        if !notes.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isBelowWords {
                    Theme.line.frame(height: 1).padding(.top, 18).padding(.bottom, 8)
                }
                // Fades before the gap closes.
                ForEach(notes) {
                    NoteRow(note: $0, swiped: $swiped)
                        .transition(.opacity.animation(.easeOut(duration: 0.1)))
                }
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

/// A note that opens with a tap and slides aside to be deleted.
private struct NoteRow: View {
    private enum Part { case text, delete }

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let note: Note
    @Binding var swiped: Int64?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    link.containerRelativeFrame(.horizontal).id(Part.text)
                    deleteButton.id(Part.delete)
                }
                .scrollTargetLayout()
                .onGeometryChange(for: Bool.self) {
                    $0.frame(in: .scrollView).minX < -Theme.minimumTarget
                } action: { isOpen in
                    if isOpen { swiped = note.id } else if swiped == note.id { swiped = nil }
                }
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
            .onChange(of: swiped) {
                if let swiped, swiped != note.id { withAnimation(.snappy) { scroll.scrollTo(Part.text) } }
            }
        }
    }

    private var deleteButton: some View {
        Button(action: delete) {
            Glyph(.delete, size: 22)
                .foregroundStyle(Theme.background)
                .frame(width: 52, height: 52)
                .background(Theme.text, in: .circle)
                .padding(.leading, Theme.margin)
        }
        .buttonStyle(PressedStyle(scale: 0.92))
        // Fades in as it comes, so that it never waits beside the notes on a wide screen.
        .visualEffect { button, place in
            let hidden = place.frame(in: .scrollView).maxX - (place.bounds(of: .scrollView)?.width ?? 0)
            return button.opacity(1 - hidden / place.size.width)
        }
        // VoiceOver has this as an action of the note.
        .accessibilityHidden(true)
    }

    private func delete() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { app.delete(note) }
    }

    private var link: some View {
        NavigationLink(value: Screen.note(note.id)) {
            VStack(alignment: .leading, spacing: 6) {
                // Three rows need no more of it, and hours of text take long to lay out.
                Text(note.text.prefix(400))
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
        .accessibilityAction(named: localized("common_delete"), delete)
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
