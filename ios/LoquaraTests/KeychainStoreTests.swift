import XCTest

@testable import Loquara

@MainActor
final class KeychainStoreTests: XCTestCase {
    private let store = KeychainStore(service: "io.loquara.tests." + UUID().uuidString)

    override func setUp() async throws {
        store.set(true, forKey: "probe")
        try XCTSkipUnless(store.bool(forKey: "probe"), "this build has no keychain")
        store.removeAll()
    }

    override func tearDown() async throws { store.removeAll() }

    func testKeepsEveryKindOfValue() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        store.set("text", forKey: "string")
        store.set(Data([1, 2]), forKey: "data")
        store.set(12.5, forKey: "number")
        store.set(date, forKey: "date")
        store.set(["a", "b"], forKey: "list")
        XCTAssertEqual(store.string(forKey: "string"), "text")
        XCTAssertEqual(store.data(forKey: "data"), Data([1, 2]))
        XCTAssertEqual(store.object(forKey: "number") as? Double, 12.5)
        XCTAssertEqual(store.object(forKey: "date") as? Date, date)
        XCTAssertEqual(store.stringArray(forKey: "list"), ["a", "b"])
        XCTAssertEqual(Set(store.keys), ["string", "data", "number", "date", "list"])
    }

    func testReplacesAndRemoves() {
        store.set("old", forKey: "a")
        store.set("new", forKey: "a")
        XCTAssertEqual(store.string(forKey: "a"), "new")
        store.set(nil, forKey: "a")
        XCTAssertNil(store.object(forKey: "a"))
        XCTAssertEqual(store.keys, [])
    }

    /// The whole way of a dictation between the app and a keyboard without the App Group.
    func testCarriesADictation() {
        let app = SharedState(defaults: store)
        let keyboard = SharedState(defaults: store)
        let field = TextTarget(document: UUID())
        let start = SharedState.Start(id: UUID(), target: field)
        keyboard.keyboardRequest.leave(start)
        XCTAssertEqual(app.keyboardRequest.take(), start)
        app.pending.expect(start.target)
        app.status = DictationStatus(phase: .recording, id: start.id)
        XCTAssertEqual(keyboard.status.id, start.id)
        keyboard.orders.finish(start.id, for: field)
        XCTAssertEqual(app.orders.finishTarget(start.id), field)
        app.pending.offer("Hello.")
        XCTAssertEqual(keyboard.pending.take(at: field), "Hello.")
        XCTAssertNil(keyboard.pending.takeAnywhere())
        app.orders.forgetOld(except: [], now: .now + 2 * 86_400)
        XCTAssertNil(keyboard.orders.finishTarget(start.id))
    }

    func testSettingsReachTheOtherProcess() {
        let app = SettingsStore(file: Sandbox().settingsFile, store: store)
        app.update { $0.withLanguage("pl") }
        let keyboard = SettingsStore(file: Sandbox().settingsFile, store: store)
        XCTAssertEqual(keyboard.value, app.value)
        keyboard.update { $0.with(\.style, .list) }
        app.reload()
        XCTAssertEqual(app.value.style, .list)
    }

    func testSettingsOfAnOlderVersionAreShared() {
        let file = Sandbox().settingsFile
        SettingsStore(file: file).update { $0.withLanguage("pl") }
        _ = SettingsStore(file: file, store: store)
        XCTAssertEqual(SettingsStore(file: Sandbox().settingsFile, store: store).value.languages, ["pl"])
    }
}
