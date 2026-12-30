import XCTest

@testable import Loquara

@MainActor
private final class FakeMicrophone: AudioCapture {
    enum Use {
        case off, standby, recording
    }

    var onPaused: (Bool) -> Void = { _ in }
    var isPermitted = true
    var allowsAsking = true
    var isBroken = false
    var usesHeadset = false
    private(set) var use = Use.off
    private(set) var starts = 0
    private(set) var phoneSwitches = 0
    private(set) var resumes = 0
    /// Called while the microphone starts.
    var whileStarting: () -> Void = {}
    private var sink: SampleSink?

    func requestPermission() async -> Bool {
        isPermitted = allowsAsking
        return isPermitted
    }

    func prepare() {}

    func start(_ choice: MicrophoneChoice, into sink: @escaping SampleSink) async throws {
        whileStarting()
        if isBroken { throw CancellationError() }
        self.sink = sink
        use = .recording
        starts += 1
    }

    func switchToPhone() { phoneSwitches += 1 }
    func resume() { resumes += 1 }

    func standBy() {
        use = .standby
        sink = nil
    }

    func stop() {
        use = .off
        sink = nil
    }

    func hear(_ level: Float = 0.5, seconds: Double = 0.1) {
        guard let sink else { return }
        [Float](repeating: level, count: Int(seconds * Double(Recording.sampleRate))).withUnsafeBufferPointer(sink)
    }
}

@MainActor
final class DictationControllerTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private let microphone = FakeMicrophone()
    private let field = TextTarget(document: UUID())
    private var isActive = true
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private lazy var shared = SharedState(defaults: sandbox.defaults)
    private lazy var settings = SettingsStore(file: sandbox.settingsFile)
    private lazy var notes = try! NoteStore(path: ":memory:")
    private lazy var packs = LanguagePacks(core: core, settings: settings)
    private lazy var dictation = Dictation(
        core: core,
        packs: packs,
        settings: settings,
        notes: notes,
        shared: shared,
        signal: LiveSignal(file: sandbox.folder.appending(path: "signal")),
        recordings: RecordingFolder(url: sandbox.folder.appending(path: "recordings")),
        copy: { _ in }
    )
    private lazy var controller = DictationController(
        dictation: dictation,
        packs: packs,
        settings: settings,
        microphone: microphone,
        shared: shared,
        activity: nil,
        isActive: { [unowned self] in isActive },
        clock: { [unowned self] in now }
    )

    override func setUp() async throws {
        core.transcript = Transcript(text: "Hello.", language: "en")
        await packs.add(["en"]).value
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testTogglingStartsAndFinishes() async {
        await controller.toggle()?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertEqual(microphone.use, .recording)
        microphone.hear()
        await controller.toggle()?.value
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
        XCTAssertNil(shared.pending.takeAnywhere(), "only the keyboard gets the text inserted")
    }

    func testRecordingWaitsForAnInterruptionToEnd() async {
        await controller.start()
        microphone.hear()
        microphone.onPaused(true)
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(dictation.state.isPaused)
        microphone.onPaused(false)
        XCTAssertFalse(dictation.state.isPaused)
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(core.heardSamples, 2 * Recording.sampleRate / 10)
    }

    func testCanBeFinishedWhilePaused() async {
        shared.keyboardRequest.leave(for: field)
        await controller.open(AppURL.start)?.value
        microphone.hear()
        microphone.onPaused(true)
        await controller.finish()?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertEqual(microphone.use, .off, "there is no microphone to keep open")
        XCTAssertNil(controller.standsByUntil)
    }

    func testReturningToTheAppOrKeyboardTriesToResume() async {
        await controller.start()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: DarwinNotification.keyboardAppeared.name, object: nil)
        await Task.yield()
        XCTAssertGreaterThanOrEqual(microphone.resumes, 2)
    }

    func testDiscardingMakesNoNote() async {
        await controller.start()
        controller.discard()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertEqual(notes.notes, [])
    }

    func testDiscardingAStartKeepsTheMicrophoneOff() async {
        microphone.whileStarting = { [unowned self] in controller.discard() }
        await controller.start()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(dictation.state, DictationState())
        let isDone = await controller.toggleFromIntent()
        XCTAssertTrue(isDone, "the app must not open to try again")
        XCTAssertEqual(microphone.use, .off)
        microphone.whileStarting = {}
        await controller.start()
        XCTAssertEqual(dictation.state.phase, .recording)
    }

    func testOtherAppsCannotDiscard() async {
        await controller.start()
        NotificationCenter.default.post(name: DarwinNotification.discardRequested.name, object: nil)
        await Task.yield()
        XCTAssertEqual(dictation.state.phase, .recording)
        shared.discardRequest.leave()
        NotificationCenter.default.post(name: DarwinNotification.discardRequested.name, object: nil)
        await Task.yield()
        XCTAssertEqual(dictation.state.phase, .idle)
    }

    func testProblemsAreExplained() async {
        microphone.isPermitted = false
        microphone.allowsAsking = false
        await controller.start()
        XCTAssertEqual(dictation.state.error, .microphoneDenied)
        microphone.isPermitted = true
        microphone.isBroken = true
        await controller.start()
        XCTAssertEqual(dictation.state.error, .microphoneFailed)
        core.downloadFailure = .network
        settings.update { _ in Settings(languages: ["pl"]) }
        await controller.start()
        XCTAssertEqual(dictation.state.error, .languageNotReady)
        settings.update { _ in Settings() }
        await controller.start()
        XCTAssertEqual(dictation.state.error, .noLanguage)
    }

    func testDeadHeadsetIsReplacedByThePhone() async throws {
        microphone.usesHeadset = true
        await controller.start()
        microphone.hear(0, seconds: 1)
        try await wait { dictation.state.advice == .silent }
        microphone.hear(0)
        try await wait { dictation.levels.count >= 33 }
        now += 2
        microphone.hear(0)
        try await wait { microphone.phoneSwitches == 1 }

        controller.discard()
        settings.update { $0.with(\.microphone, .headset) }
        await controller.start()
        microphone.hear(0, seconds: 1)
        try await wait { dictation.state.advice == .silent }
        microphone.hear(0)
        try await wait { dictation.levels.count >= 33 }
        now += 2
        microphone.hear(0)
        try await wait { dictation.levels.count >= 36 }
        XCTAssertEqual(microphone.phoneSwitches, 1, "the user wants the headset")
    }

    // MARK: - Intents

    func testRequestWaitsUntilTheAppIsActive() async {
        isActive = false
        shared.toggleRequest.leave()
        XCTAssertNil(controller.takeRequest())
        isActive = true
        await controller.takeRequest()?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertNil(controller.takeRequest())
    }

    func testIntentWorksInTheBackground() async {
        isActive = false
        var isDone = await controller.toggleFromIntent()
        XCTAssertTrue(isDone)
        XCTAssertEqual(dictation.state.phase, .recording)
        microphone.hear()
        isDone = await controller.toggleFromIntent()
        XCTAssertTrue(isDone)
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
    }

    func testIntentNeedsTheAppWhenIOSRefusesTheMicrophone() async {
        microphone.isBroken = true
        var isDone = await controller.toggleFromIntent()
        XCTAssertFalse(isDone)
        XCTAssertNil(dictation.state.error, "the opened app tries again")
        microphone.isBroken = false
        microphone.isPermitted = false
        isDone = await controller.toggleFromIntent()
        XCTAssertFalse(isDone, "iOS can only ask in the app")
    }

    // MARK: - Keyboard

    func testOnlyTheKeyboardMayStartWithAURL() async {
        XCTAssertNil(controller.open(AppURL.start), "another app has no mark")
        XCTAssertNil(controller.open(AppURL.open))
        shared.keyboardRequest.leave(for: field)
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(controller.startedFromKeyboard)
        microphone.hear()
        await controller.open(AppURL.finish)?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
    }

    func testKeyboardIsRememberedUntilTheAppIsActive() async {
        isActive = false
        shared.keyboardRequest.leave(for: field)
        XCTAssertNil(controller.open(AppURL.start))
        isActive = true
        await controller.takeRequest()?.value
        XCTAssertTrue(controller.startedFromKeyboard)
    }

    func testRequestOfAKeyboardDoesNotColourALaterDictation() async {
        isActive = false
        shared.keyboardRequest.leave(for: field)
        controller.open(AppURL.start)
        shared.startRequest.leave(for: field, now: .now - 60)
        isActive = true
        XCTAssertNil(controller.takeRequest(), "too old")

        shared.toggleRequest.leave()
        await controller.takeRequest()?.value
        XCTAssertFalse(controller.startedFromKeyboard)
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
        XCTAssertNil(shared.pending.takeAnywhere(now: .now))
    }

    func testTextFinishedElsewhereWaitsForItsField() async {
        shared.keyboardRequest.leave(for: field)
        await controller.open(AppURL.start)?.value
        microphone.hear()
        await controller.finish()?.value
        let other = TextTarget(keyboard: UUID(), document: UUID())
        XCTAssertNil(shared.pending.take(at: other))
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
    }

    func testKeyboardFinishesWhatStartedInTheApp() async {
        await controller.start()
        microphone.hear()
        let keyboard = TextTarget(keyboard: UUID(), document: UUID())
        shared.finishRequest.leave(for: keyboard)
        await controller.finish()?.value
        XCTAssertNil(shared.pending.take(at: field), "another keyboard")
        XCTAssertEqual(shared.pending.take(at: keyboard), "Hello.")
        XCTAssertNil(shared.pending.takeAnywhere())
        XCTAssertNotNil(controller.standsByUntil)
    }

    private func dictateFromKeyboard() async {
        shared.keyboardRequest.leave(for: field)
        await controller.open(AppURL.start)?.value
        microphone.hear()
        await controller.finish()?.value
    }

    func testStandbyStartsWithoutTheApp() async {
        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .standby)
        XCTAssertEqual(controller.standsByUntil, now + 300)
        XCTAssertTrue(shared.status.isStandingBy)

        isActive = false
        XCTAssertNil(controller.takeStandbyRequest(), "another app has no mark")
        shared.keyboardRequest.leave(for: field)
        await controller.takeStandbyRequest()?.value
        XCTAssertEqual(microphone.use, .recording)
        XCTAssertFalse(shared.status.isStandingBy)
        XCTAssertNil(shared.pending.take(at: field), "the text before it was not inserted, and it is too late now")
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertEqual(microphone.use, .standby)
    }

    func testStandbyEnds() async {
        await dictateFromKeyboard()
        controller.endStandby()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(shared.status, DictationStatus())
        shared.keyboardRequest.leave(for: field)
        XCTAssertNil(controller.takeStandbyRequest())

        await dictateFromKeyboard()
        microphone.onPaused(true)
        XCTAssertEqual(microphone.use, .off, "a call ends it")

        settings.update { $0.with(\.standbyMinutes, 0) }
        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .off)
    }
}
