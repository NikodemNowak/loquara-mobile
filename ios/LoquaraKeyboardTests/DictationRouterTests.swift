import XCTest

@MainActor
private final class FakeHost: KeyboardHost {
    var canRecord = false
    var isOnScreen = true
    var document: UUID? = UUID()
    private(set) var opened: [URL] = []
    private(set) var inserted: [String] = []

    func open(_ url: URL) { opened.append(url) }
    func insertDictated(_ text: String) { inserted.append(text) }
}

@MainActor
final class DictationRouterTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    private let host = FakeHost()
    private let microphone = FakeMicrophone()
    private lazy var signal = LiveSignal(file: folder.appending(path: "signal"))
    private lazy var model = makeModel()
    private lazy var router = DictationRouter(
        model: model,
        shared: shared,
        host: host,
        patience: .milliseconds(100)
    )

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func makeModel() -> KeyboardModel {
        let settings = SettingsStore(file: folder.appending(path: "settings.json"))
        settings.update { $0.withLanguage("pl") }
        let dictation = KeyboardDictation(
            core: FakeCore(),
            microphone: microphone,
            settings: settings,
            shared: shared,
            inbox: NoteInbox(folder: folder.appending(path: "inbox")),
            recordings: RecordingFolder(url: folder.appending(path: "recordings")),
            recognition: RecognitionGuard(defaults: shared.defaults, availableMemory: { nil }),
            copy: { _ in }
        )
        return KeyboardModel(settings: settings, dictation: dictation, shared: shared, signal: signal)
    }

    private func waitForTheApp() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    private func appShows(_ status: DictationStatus) {
        signal.beat()
        shared.status = status
        router.onStateChanged()
    }

    func testAppOpensWhenTheKeyboardCannotRecord() {
        router.toggle()
        XCTAssertEqual(host.opened, [AppURL.start])
        XCTAssertEqual(shared.keyboardRequest.take(), TextTarget(document: host.document))
    }

    func testKeyboardRecordsWhenItCan() {
        host.canRecord = true
        router.toggle()
        XCTAssertTrue(microphone.isOn)
        XCTAssertEqual(host.opened, [])
    }

    func testDiscardWhileTheMicrophoneStarts() {
        host.canRecord = true
        router.toggle()
        router.toggle()
        XCTAssertTrue(microphone.isOn, "still starting")
        router.discard()
        XCTAssertFalse(microphone.isOn)
        XCTAssertFalse(shared.discardRequest.take(), "the app has nothing to do with it")
        microphone.onEvent(.started)
        XCTAssertEqual(model.status.phase, .idle)
    }

    func testStandbyIsAskedFirst() async throws {
        appShows(DictationStatus(isStandingBy: true))
        router.toggle()
        XCTAssertEqual(shared.keyboardRequest.take(), TextTarget(document: host.document))
        appShows(DictationStatus(phase: .recording))
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [])
    }

    func testAppOpensWhenTheStandbyDoesNotAnswer() async throws {
        appShows(DictationStatus(isStandingBy: true))
        router.toggle()
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [AppURL.start])
    }

    func testDiscardWhileTheStandbyStarts() async throws {
        appShows(DictationStatus(isStandingBy: true))
        router.toggle()
        router.discard()
        XCTAssertNil(shared.keyboardRequest.take())
        XCTAssertTrue(shared.discardRequest.take(), "the app may have begun")
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [])
    }

    func testTextComesToTheKeyboardThatFinished() {
        appShows(DictationStatus(phase: .recording))
        router.toggle()
        let target = shared.finishRequest.take()
        XCTAssertNotNil(target?.keyboard)
        shared.pending.offer("Hi.", to: target!)

        let other = FakeHost()
        let otherRouter = DictationRouter(model: makeModel(), shared: shared, host: other)
        otherRouter.onAppear()
        XCTAssertEqual(other.inserted, [])
        router.onStateChanged()
        router.onStateChanged()
        XCTAssertEqual(host.inserted, ["Hi."])
    }

    func testTextFinishedElsewhereNeedsTheSameFieldOrATap() {
        shared.pending.offer("Hi.", to: TextTarget(document: UUID()))
        router.onAppear()
        XCTAssertEqual(host.inserted, [])
        XCTAssertTrue(model.hasPendingText)
        router.insertLast()
        XCTAssertEqual(host.inserted, ["Hi."])
        XCTAssertFalse(model.hasPendingText)

        shared.pending.offer("Back.", to: TextTarget(document: host.document))
        host.isOnScreen = false
        router.onStateChanged()
        XCTAssertEqual(host.inserted, ["Hi."])
        host.isOnScreen = true
        router.onAppear()
        XCTAssertEqual(host.inserted, ["Hi.", "Back."])
    }

    func testFinishOpensAnAppThatDoesNotAnswer() async throws {
        appShows(DictationStatus(phase: .recording))
        router.toggle()
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [AppURL.finish])
        XCTAssertNotNil(shared.finishRequest.take())
    }
}
