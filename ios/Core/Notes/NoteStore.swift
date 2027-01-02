import Foundation
import Observation
import os

/// Notes in a private database, newest first.
///
/// It is not in the App Group: iOS kills apps that are suspended while they lock a file there.
@MainActor
@Observable
final class NoteStore {
    private(set) var notes: [Note] = [] {
        didSet { onChange(notes) }
    }

    @ObservationIgnored var onChange: ([Note]) -> Void = { _ in }
    private let database: Database

    init(path: String) throws {
        database = try Database(path: path)
        try database.run(
            """
            CREATE TABLE IF NOT EXISTS notes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                text TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                duration_ms INTEGER NOT NULL,
                language TEXT NOT NULL,
                trace BLOB NOT NULL
            )
            """
        )
        notes = try load()
    }

    /// Returns the saved note with its id.
    @discardableResult
    func add(_ note: Note) throws -> Note {
        try insert(note)
        var saved = note
        saved.id = database.lastInsertedID
        // A recovered recording may be older than other notes.
        notes.insert(saved, at: notes.firstIndex { $0.createdAt <= saved.createdAt } ?? notes.endIndex)
        return saved
    }

    /// Adds all of them or none.
    func add(contentsOf added: [Note]) throws {
        try database.transaction {
            for note in added { try insert(note) }
        }
        notes = try load()
    }

    func setText(_ text: String, of id: Int64) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].text != text else { return }
        notes[index].text = text
        save { try database.run("UPDATE notes SET text = ? WHERE id = ?", .text(text), .integer(id)) }
    }

    /// Replaces both text and detected language after reading the same recording again.
    func replace(_ text: String, language: String, of id: Int64) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].text = text
        notes[index].language = language
        save {
            try database.run(
                "UPDATE notes SET text = ?, language = ? WHERE id = ?",
                .text(text),
                .text(language),
                .integer(id)
            )
        }
    }

    func delete(_ id: Int64) {
        notes.removeAll { $0.id == id }
        save { try database.run("DELETE FROM notes WHERE id = ?", .integer(id)) }
    }

    /// Puts a deleted note back.
    func restore(_ note: Note) {
        let index = notes.firstIndex { $0.createdAt <= note.createdAt } ?? notes.endIndex
        notes.insert(note, at: index)
        save { try insert(note) }
    }

    func deleteAll() {
        notes = []
        save { try database.run("DELETE FROM notes") }
    }

    /// The screen has already changed; a failure only matters after a restart.
    private func save(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            Logger.loquara.error("A change to the notes could not be saved: \(String(describing: error))")
        }
    }

    /// A note without an id gets a new one.
    private func insert(_ note: Note) throws {
        try database.run(
            """
            INSERT INTO notes (id, text, created_at, duration_ms, language, trace)
            VALUES (NULLIF(?, 0), ?, ?, ?, ?, ?)
            """,
            .integer(note.id),
            .text(note.text),
            .integer(Int64((note.createdAt.timeIntervalSince1970 * 1000).rounded())),
            .integer(Int64((note.duration * 1000).rounded())),
            .text(note.language),
            .blob(note.trace.bars)
        )
    }

    private func load() throws -> [Note] {
        try database.query(
            """
            SELECT id, text, created_at, duration_ms, language, trace FROM notes
            ORDER BY created_at DESC, id DESC
            """
        ) { row in
            Note(
                id: row.integer(0),
                text: row.text(1),
                createdAt: Date(timeIntervalSince1970: Double(row.integer(2)) / 1000),
                duration: Double(row.integer(3)) / 1000,
                language: row.text(4),
                trace: VoiceTrace(bars: row.blob(5))
            )
        }
    }
}
