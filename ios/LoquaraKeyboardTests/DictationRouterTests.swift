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

    func testTypingMakesTheQuestionSmallAndOnlyTheCrossSaysNo() {
        var offer = ForeignOffer(
            recordingID: UUID(),
            noteID: nil,
            createdAt: .now,
            duration: 6,
            code: "de",
            languageName: "German",
            downloadMB: 35,
            surface: .keyboard
        )
        offer.fromKeyboard = true
        shared.foreignOffer = offer
        model.refresh()

        model.collapseForeignOffer()
        XCTAssertTrue(model.isForeignCollapsed)
        XCTAssertNotNil(model.foreignOffer)
        XCTAssertNil(shared.foreignAnswer)

        model.closeForeignOffer()
        XCTAssertNil(model.foreignOffer)
        XCTAssertEqual(shared.foreignAnswer?.choice, .decline)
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
        XCTAssertEqual(shared.keyboardRequest.take()?.target, TextTarget(document: host.document))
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
        microphone.onEvent(.started)
        XCTAssertEqual(model.status.phase, .idle)
    }

    func testTextDoesNotFollowTheKeyboardIntoAnotherField() async throws {
        host.canRecord = true
        router.toggle()
        microphone.onEvent(.started)
        microphone.onEvent(.samples([Float](repeating: 0.25, count: 500)))
        router.toggle()
        host.document = UUID()
        for _ in 0..<200 where model.status.phase != .idle { try await Task.sleep(for: .milliseconds(10)) }
        router.onStateChanged()
        XCTAssertEqual(host.inserted, [])
        XCTAssertTrue(model.hasPendingText)
        router.insertLast()
        XCTAssertEqual(host.inserted, ["Cześć."])
    }

    func testASlipHereDoesNotEndTheTimeToRestoreInTheApp() {
        let id = UUID()
        host.canRecord = true
        appShows(DictationStatus(id: id, restorableUntil: .now + 8))
        router.toggle()
        XCTAssertFalse(shared.orders.isDiscarded(id))
        router.discard()
        XCTAssertNotNil(model.status.restorableUntil)
    }

    func testStandbyIsAskedFirst() async throws {
        appShows(DictationStatus(isStandingBy: true))
        router.toggle()
        XCTAssertEqual(shared.keyboardRequest.take()?.target, TextTarget(document: host.document))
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
        let start = shared.keyboardRequest.take()!
        router.discard()
        XCTAssertTrue(shared.orders.isDiscarded(start.id), "the app has already accepted it")
        appShows(DictationStatus(phase: .recording, id: start.id))
        XCTAssertEqual(model.status.phase, .idle)
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [])
    }

    func testTextComesToTheKeyboardThatFinished() {
        let id = UUID()
        appShows(DictationStatus(phase: .recording, id: id))
        router.toggle()
        let target = shared.orders.finishTarget(id)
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
        let id = UUID()
        appShows(DictationStatus(phase: .recording, id: id))
        router.toggle()
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [AppURL.finish])
        XCTAssertNotNil(shared.orders.finishTarget(id))
    }

    func testDiscardedDictationOfTheAppCanBeRestoredHere() {
        let id = UUID()
        appShows(DictationStatus(phase: .recording, id: id, isWorthRestoring: true))
        router.discard()
        XCTAssertEqual(model.status.phase, .idle)
        XCTAssertNotNil(model.status.restorableUntil, "even before the app answers")
        shared.orders.forget(id)
        appShows(DictationStatus(id: id, restorableUntil: .now + 8))
        XCTAssertNotNil(model.status.restorableUntil)
        router.restore()
        XCTAssertEqual(shared.orders.finishTarget(id)?.document, host.document)
        XCTAssertNotNil(shared.orders.finishTarget(id)?.keyboard)
    }

    func testSuspendedAppIsOpenedToRestore() async throws {
        let id = UUID()
        appShows(DictationStatus(phase: .recording, id: id, isPaused: true, isWorthRestoring: true))
        router.discard()
        router.restore()
        XCTAssertNotNil(shared.orders.finishTarget(id))
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [AppURL.finish])
    }

    func testDiscardedDictationIsGoneAfterAMoment() {
        let id = UUID()
        appShows(DictationStatus(phase: .recording, id: id, isPaused: true, isWorthRestoring: true))
        shared.orders.discard(id, now: .now - 9)
        router.onStateChanged()
        XCTAssertEqual(model.status, DictationStatus())
        router.restore()
        XCTAssertNil(shared.orders.finishTarget(id))
        appShows(DictationStatus(id: UUID(), restorableUntil: .now - 1))
        XCTAssertEqual(model.status, DictationStatus())
    }

    func testLongDictationHereReplacesTheDiscardedOneOfTheApp() async throws {
        let id = UUID()
        host.canRecord = true
        appShows(DictationStatus(id: id, restorableUntil: .now + 8))
        router.toggle()
        microphone.onEvent(.started)
        for _ in 0..<160 { microphone.onEvent(.samples([Float](repeating: 0.25, count: 500))) }
        for _ in 0..<200 where !shared.orders.isDiscarded(id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(shared.orders.isDiscarded(id))
        XCTAssertEqual(model.status.phase, .recording)
    }

    func testRunningDictationOfTheAppShowsBeforeTheDiscardedOneHere() async throws {
        host.canRecord = true
        router.toggle()
        microphone.onEvent(.started)
        for _ in 0..<160 { microphone.onEvent(.samples([Float](repeating: 0.25, count: 500))) }
        for _ in 0..<200 where model.levels.count < 150 { try await Task.sleep(for: .milliseconds(10)) }
        router.discard()
        XCTAssertNotNil(model.status.restorableUntil)
        appShows(DictationStatus(phase: .recording, id: UUID()))
        XCTAssertEqual(model.status.phase, .recording)
        appShows(DictationStatus())
        XCTAssertNotNil(model.status.restorableUntil)
    }

    func testDiscardedDictationStaysAwayWhateverASuspendedAppSays() async throws {
        let status = DictationStatus(phase: .recording, id: UUID(), isPaused: true)
        appShows(status)
        router.discard()
        XCTAssertEqual(model.status.phase, .idle)
        appShows(DictationStatus(phase: .recording, id: status.id))
        XCTAssertEqual(model.status.phase, .idle, "the app does not know it yet")
        try await waitForTheApp()
        XCTAssertEqual(host.opened, [])
        appShows(DictationStatus(phase: .recording, id: UUID()))
        XCTAssertEqual(model.status.phase, .recording, "another one")
    }
}
