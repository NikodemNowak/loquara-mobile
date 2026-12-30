import XCTest

@testable import Loquara

@MainActor
final class NoteTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        return calendar
    }

    private func note(_ id: Int64, _ day: Int, _ hour: Int, _ minute: Int, _ text: String) -> Note {
        let time = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
        return Note(id: id, text: text, createdAt: calendar.date(from: time)!)
    }

    private var notes: [Note] {
        [
            note(1, 29, 23, 59, "Kupić mleko i chleb"),
            note(3, 30, 8, 0, "Zadzwonić do Łucji"),
            note(2, 30, 0, 1, "Mleko już jest"),
        ]
    }

    func testGroupsByLocalDayNewestFirst() {
        let days = notes.byDay(calendar: calendar)
        XCTAssertEqual(days.map { calendar.component(.day, from: $0.date) }, [30, 29])
        XCTAssertEqual(days.map { $0.notes.map(\.id) }, [[3, 2], [1]])
    }

    func testFindsNotesWithAllWordsInAnyOrder() {
        func found(_ query: String) -> [Int64] {
            notes.byDay(query: query, calendar: calendar).flatMap(\.notes).map(\.id)
        }
        XCTAssertEqual(found("mleko"), [2, 1])
        XCTAssertEqual(found("chleb  MLEKO"), [1])
        XCTAssertEqual(found("łucji"), [3])
        XCTAssertEqual(found("masło"), [])
    }

    func testExportsAsMarkdownOldestFirst() {
        XCTAssertEqual(
            notes.toMarkdown(timeZone: calendar.timeZone),
            """
            ## 2026-12-29 23:59

            Kupić mleko i chleb

            ## 2026-12-30 00:01

            Mleko już jest

            ## 2026-12-30 08:00

            Zadzwonić do Łucji

            """
        )
    }

    func testTraceHasFixedNumberOfBarsUpToTheLoudestMoment() {
        let trace = VoiceTrace(levels: (0..<1000).map { $0 < 500 ? 0.1 : 0.2 })
        XCTAssertEqual(trace.bars.count, VoiceTrace.barCount)
        XCTAssertEqual(trace.bars.first, 50)
        XCTAssertEqual(trace.bars.last, 100)
        XCTAssertEqual(VoiceTrace(levels: [0.5, 1]).bars.count, VoiceTrace.barCount)
        XCTAssertEqual(VoiceTrace(levels: []), .empty)
        XCTAssertEqual(VoiceTrace(levels: [0, 0]), .empty)
    }
}

@MainActor
final class NoteStoreTests: XCTestCase {
    private let path = Sandbox().folder.appending(path: "notes.db").path(percentEncoded: false)

    private func open() throws -> NoteStore { try NoteStore(path: path) }

    private func note(_ text: String, at time: TimeInterval) -> Note {
        Note(text: text, createdAt: Date(timeIntervalSince1970: time))
    }

    func testNotesSurviveRestartNewestFirst() throws {
        let store = try open()
        var first = note("first 'quoted' ąę", at: 1)
        first.duration = 1.5
        first.language = "pl"
        first.trace = VoiceTrace(bars: [0, 100])
        first = try store.add(first)
        let second = try store.add(note("second", at: 2))
        first.text = "changed"
        store.setText("changed", of: first.id)
        XCTAssertEqual(store.notes, [second, first])
        XCTAssertEqual(try open().notes, [second, first])
    }

    func testDeletedNoteCanBeRestoredInItsPlace() throws {
        let store = try open()
        let notes = try (1...3).map { try store.add(note("note \($0)", at: TimeInterval($0))) }
        store.delete(notes[1].id)
        XCTAssertEqual(try open().notes, [notes[2], notes[0]])
        store.restore(notes[1])
        XCTAssertEqual(store.notes, notes.reversed())
        XCTAssertEqual(try open().notes, notes.reversed())
        store.deleteAll()
        XCTAssertEqual(try open().notes, [])
    }
}
