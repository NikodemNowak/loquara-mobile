import XCTest

@testable import Loquara

@MainActor
final class SettingsTests: XCTestCase {
    private let settings = Settings(languages: ["pl", "en"])

    func testDetectsAmongSeveralLanguagesUnlessOneIsChosen() {
        XCTAssertTrue(settings.detectsLanguage)
        XCTAssertEqual(settings.activeLanguages, ["pl", "en"])
        XCTAssertEqual(settings.with(\.language, "en").activeLanguages, ["en"])
        XCTAssertFalse(settings.withoutLanguage("en").detectsLanguage)
    }

    func testSwitchesThroughAllLanguagesAndBackToDetection() {
        var current = settings
        let choices = (0..<4).map { _ in
            defer { current = current.withNextLanguage() }
            return current.language
        }
        XCTAssertEqual(choices, [nil, "pl", "en", nil])
        XCTAssertNil(Settings(languages: ["pl"]).withNextLanguage().language)
    }

    func testRemovingTheChosenLanguageReturnsToDetection() {
        XCTAssertNil(settings.with(\.language, "en").withoutLanguage("en").language)
        XCTAssertEqual(settings.with(\.language, "pl").withoutLanguage("en").language, "pl")
    }

    func testVocabularyHasNoDuplicatesOrStraySpaces() {
        let terms = settings.withTerm("  Jan   Kowalski ").withTerm("jan kowalski").withTerm(" ").withTerm("Łódź")
        XCTAssertEqual(terms.vocabulary, ["Jan Kowalski", "Łódź"])
        XCTAssertEqual(terms.withoutTerm("Jan Kowalski").vocabulary, ["Łódź"])
    }

    func testSettingsSurviveRestart() {
        let file = Sandbox().settingsFile
        let changed = Settings(
            languages: ["pl", "en"],
            language: "en",
            vocabulary: ["Łódź"],
            copyNotes: false,
            onboarded: true
        )
        SettingsStore(file: file).update { _ in changed }
        XCTAssertEqual(SettingsStore(file: file).value, changed)
    }

    func testDamagedOrOlderFileMeansDefaults() throws {
        let file = Sandbox().settingsFile
        try Data("{".utf8).write(to: file)
        XCTAssertEqual(SettingsStore(file: file).value, Settings())
        try Data(#"{"languages": ["pl"], "language": "en"}"#.utf8).write(to: file)
        XCTAssertEqual(SettingsStore(file: file).value, Settings(languages: ["pl"]))
    }

    func testChangesOfTheOtherProcessAreKept() {
        let file = Sandbox().settingsFile
        let app = SettingsStore(file: file)
        app.update { _ in settings }
        let keyboard = SettingsStore(file: file)
        keyboard.update { $0.withNextLanguage() }
        app.update { $0.withTerm("Łódź") }
        XCTAssertEqual(app.value.language, "pl")
        keyboard.reload()
        XCTAssertEqual(keyboard.value, app.value)
    }
}
