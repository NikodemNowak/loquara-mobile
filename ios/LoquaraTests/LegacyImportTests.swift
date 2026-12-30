import XCTest

@testable import Loquara

@MainActor
final class LegacyImportTests: XCTestCase {
    private struct OldItem: Encodable {
        var id = UUID().uuidString
        let text: String
        var durationMs = 1500
        var decodeMs = 40
        let createdAt: Date
    }

    private let sandbox = Sandbox()
    private lazy var settings = SettingsStore(file: sandbox.settingsFile)
    private lazy var importer = LegacyImport(container: sandbox.folder, defaults: sandbox.defaults)
    private let items = (0..<300).map {
        OldItem(text: "note \($0)", createdAt: Date(timeIntervalSince1970: 1000 - Double($0)))
    }

    func testMovesNotesVocabularyAndLanguageOnce() throws {
        let history = sandbox.folder.appending(path: "Loquara/history.json")
        let model = sandbox.folder.appending(path: "models/tinyasr-pl")
        for folder in [history.deletingLastPathComponent(), model] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(items).write(to: history)
        sandbox.defaults.set(["Łódź", "TinyASR"], forKey: "vocabulary")
        sandbox.defaults.set("cs", forKey: "language")

        let notes = try NoteStore(path: ":memory:")
        importer.run(notes: notes, settings: settings)
        importer.run(notes: notes, settings: settings)

        XCTAssertEqual(notes.notes.map(\.text), items.map(\.text))
        XCTAssertEqual(notes.notes.first?.duration, 1.5)
        XCTAssertEqual(notes.notes.first?.createdAt, items[0].createdAt)
        XCTAssertEqual(settings.value, Settings(languages: ["cs"], vocabulary: ["Łódź", "TinyASR"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path(percentEncoded: false)))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: model.deletingLastPathComponent().path(percentEncoded: false))
        )
    }

    func testMovesHistoryOfTheOldestVersions() throws {
        sandbox.defaults.set(try JSONEncoder().encode(items), forKey: "history")
        let notes = try NoteStore(path: ":memory:")
        importer.run(notes: notes, settings: settings)
        XCTAssertEqual(notes.notes.count, items.count)
        XCTAssertNil(sandbox.defaults.data(forKey: "history"))
        XCTAssertEqual(settings.value, Settings())
    }
}
