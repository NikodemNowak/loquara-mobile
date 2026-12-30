import Foundation

struct Note: Identifiable, Hashable {
    var id: Int64 = 0
    var text: String
    var createdAt: Date
    var duration: TimeInterval = 0
    /// Code of the language that was spoken, empty when unknown.
    var language = ""
    /// Loudness over the recording, drawn as the note's voice trace.
    var trace = VoiceTrace.empty
}

extension Note {
    init(_ entry: NoteInbox.Entry) {
        self.init(
            text: entry.text,
            createdAt: entry.createdAt,
            duration: entry.duration,
            language: entry.language,
            trace: VoiceTrace(bars: entry.trace)
        )
    }
}

struct DayOfNotes: Identifiable, Equatable {
    /// The start of the day.
    let date: Date
    let notes: [Note]

    var id: Date { date }
}

extension [Note] {
    /// Notes with all words of `query`, newest first, grouped by the day they were made.
    func byDay(query: String = "", calendar: Calendar = .current) -> [DayOfNotes] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let found = filter { note in words.allSatisfy { note.text.localizedStandardContains($0) } }
        return Dictionary(grouping: found) { calendar.startOfDay(for: $0.createdAt) }
            .map { day, notes in DayOfNotes(date: day, notes: notes.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.date > $1.date }
    }

    /// All notes as Markdown, oldest first.
    func toMarkdown(timeZone: TimeZone = .current) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = timeZone
        time.dateFormat = "yyyy-MM-dd HH:mm"
        return sorted { $0.createdAt < $1.createdAt }
            .map { "## \(time.string(from: $0.createdAt))\n\n\($0.text)" }
            .joined(separator: "\n\n") + "\n"
    }
}
