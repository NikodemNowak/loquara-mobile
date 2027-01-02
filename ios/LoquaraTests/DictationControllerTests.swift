import XCTest

@testable import Loquara

@MainActor
private final class FakeMicrophone: AudioCapture {
    enum Use {
        case off, standby, recording
    }

    var onPaused: (Bool) -> Void = { _ in }
    var beforeResuming: () -> Void = {}
    var isPermitted = true
    var allowsAsking = true
    var isBroken = false
    var usesHeadset = false
    private(set) var quietsOthers = false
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

    func start(_ choice: MicrophoneChoice, quietingOthers: Bool, into sink: @escaping SampleSink) async throws {
        whileStarting()
        if isBroken { throw CancellationError() }
        self.sink = sink
        quietsOthers = quietingOthers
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
private final class FeltHaptics: HapticPlayer {
    private(set) var played: [Haptic] = []

    func prepare() {}
    func play(_ haptic: Haptic) { played.append(haptic) }
}

@MainActor
final class DictationControllerTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private let microphone = FakeMicrophone()
    private let field = TextTarget(document: UUID())
    private lazy var request = SharedState.Start(id: UUID(), target: field)
    private var isActive = true
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private var timeToRestore: TimeInterval = 60
    private let felt = FeltHaptics()
    private lazy var shared = SharedState(defaults: sandbox.defaults)
    private lazy var settings = SettingsStore(file: sandbox.settingsFile)
    private lazy var notes = try! NoteStore(path: ":memory:")
    private lazy var packs = LanguagePacks(core: core, settings: settings)
    private lazy var recordings = RecordingFolder(url: sandbox.folder.appending(path: "recordings"))
    private lazy var dictation = Dictation(
        core: core,
        packs: packs,
        settings: settings,
        notes: notes,
        shared: shared,
        signal: LiveSignal(file: sandbox.folder.appending(path: "signal")),
        recordings: recordings,
        copy: { _ in },
        patience: .zero
    )
    private lazy var controller = DictationController(
        dictation: dictation,
        packs: packs,
        settings: settings,
        microphone: microphone,
        shared: shared,
        activity: nil,
        haptics: Haptics(
            player: felt,
            isRecording: { [unowned self] in dictation.state.phase == .recording },
            allows: { _ in true }
        ),
        isActive: { [unowned self] in isActive },
        timeToRestore: { [unowned self] in timeToRestore },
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

    func testTheHandFeelsTheStartTheEndAndTheNote() async throws {
        await controller.toggle()?.value
        microphone.hear()
        try await wait { felt.played == [.listening] }
        await controller.toggle()?.value
        try await wait { felt.played == [.listening, .ended, .written] }
    }

    func testNothingIsFeltFromTheBackground() async throws {
        isActive = false
        shared.isMicrophoneAllowed = true
        await controller.toggle()?.value
        microphone.hear()
        await controller.toggle()?.value
        XCTAssertEqual(felt.played, [])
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
        shared.keyboardRequest.leave(request)
        await controller.open(AppURL.start)?.value
        microphone.hear()
        microphone.onPaused(true)
        await controller.finish()?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertEqual(microphone.use, .off, "there is no microphone to keep open")
        XCTAssertNil(controller.standsByUntil)
    }

    func testACallDuringTheLastWordEndsTheStandby() async {
        await controller.start(request)
        microphone.hear()
        let finishing = controller.finish()
        microphone.onPaused(true)
        await finishing?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertEqual(microphone.use, .off)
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

    /// Of five seconds, which is just enough to be brought back.
    private func dictateForLong(from request: SharedState.Start? = nil) async throws {
        await controller.start(request)
        microphone.hear(seconds: 5)
        try await wait { dictation.state.isWorthRestoring }
    }

    func testDiscardedDictationCanBeRestored() async throws {
        try await dictateForLong(from: request)
        let id = dictation.state.id
        controller.discard()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(dictation.state, DictationState(id: id, restorableUntil: now + 60))
        XCTAssertEqual(shared.status, DictationStatus(id: id, restorableUntil: now + 60))
        XCTAssertEqual(recordings.ids, [], "nothing could come back after a crash")
        let restoring = controller.restore()
        XCTAssertEqual(dictation.state.phase, .transcribing)
        XCTAssertNil(controller.restore(), "only once")
        await restoring?.value
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
        XCTAssertEqual(notes.notes.map(\.duration), [5])
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertNil(shared.pending.takeAnywhere())
        try await wait { !dictation.isCheckingForeign }
        XCTAssertEqual(recordings.ids, [])
        XCTAssertNil(controller.standsByUntil, "there is no microphone to keep open")
        XCTAssertEqual(microphone.use, .off)

        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .standby, "the next one is as usual")
    }

    func testTheLastWordIsStillHeardAfterTheTap() async {
        await controller.start()
        microphone.hear()
        let finishing = controller.finish()
        XCTAssertEqual(dictation.state.phase, .transcribing)
        microphone.hear()
        await finishing?.value
        XCTAssertEqual(core.heardSamples, 2 * Recording.sampleRate / 10)
        XCTAssertEqual(microphone.use, .off)
    }

    func testASlipDoesNotEndTheTimeToRestore() async throws {
        try await dictateForLong(from: request)
        let id = dictation.state.id
        controller.discard()
        await controller.start()
        microphone.hear(seconds: 1)
        XCTAssertNil(dictation.state.restorableUntil)
        XCTAssertNil(controller.restore(), "not while the user speaks")
        controller.discard()
        XCTAssertEqual(dictation.state, DictationState(id: id, restorableUntil: now + 60))
        await controller.restore()?.value
        XCTAssertEqual(notes.notes.map(\.duration), [5])
        XCTAssertEqual(shared.pending.take(at: field), "Hello.", "in the field of the first one")
    }

    func testASlipThatBecomesANoteDoesNotEndTheTimeToRestore() async throws {
        try await dictateForLong()
        controller.discard()
        await controller.start()
        microphone.hear(seconds: 1)
        await controller.finish()?.value
        XCTAssertNotNil(dictation.state.lastNote)
        XCTAssertNotNil(dictation.state.restorableUntil)
        await controller.restore()?.value
        XCTAssertEqual(notes.notes.map(\.duration).sorted(), [1, 5])
    }

    func testShortDictationIsGoneAtOnce() async throws {
        await controller.start()
        microphone.hear(seconds: 4.9)
        try await wait { dictation.levels.count == 147 }
        controller.discard()
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertNil(controller.restore())
    }

    func testDiscardedDictationIsGoneAfterAMoment() async throws {
        timeToRestore = 0.05
        try await dictateForLong()
        controller.discard()
        XCTAssertNotNil(dictation.state.restorableUntil)
        try await wait { dictation.state == DictationState() }
        XCTAssertNil(controller.restore())
        XCTAssertEqual(shared.status, DictationStatus())
        XCTAssertEqual(notes.notes, [])
    }

    func testNextLongDictationReplacesTheDiscardedOne() async throws {
        try await dictateForLong()
        controller.discard()
        try await dictateForLong()
        await controller.finish()?.value
        XCTAssertNil(dictation.state.restorableUntil)
        XCTAssertNil(controller.restore())
        XCTAssertEqual(notes.notes.count, 1)
    }

    func testTheEndOfTheTimeToRestoreDoesNotConcernTheNextDictation() async throws {
        timeToRestore = 0.2
        try await dictateForLong()
        controller.discard()
        let isDone = await controller.toggleFromIntent()
        XCTAssertTrue(isDone)
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertNil(controller.restore())
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(dictation.state.phase, .recording, "the end of the first one does not concern it")
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(notes.notes.map(\.duration), [0.1])
    }

    func testKeyboardRestoresWhatItDiscarded() async throws {
        try await dictateForLong(from: request)
        let id = try XCTUnwrap(dictation.state.id)
        shared.orders.discard(id)
        controller.obeyKeyboard()
        XCTAssertNotNil(dictation.state.restorableUntil)
        let here = TextTarget(keyboard: UUID(), document: UUID())
        shared.orders.restore(id, for: here)
        await controller.obeyKeyboard()?.value
        XCTAssertNil(shared.pending.take(at: field))
        XCTAssertEqual(shared.pending.take(at: here), "Hello.")
        XCTAssertNil(shared.pending.takeAnywhere())
    }

    func testDictationInTheKeyboardReplacesTheDiscardedOne() async throws {
        try await dictateForLong()
        let id = try XCTUnwrap(dictation.state.id)
        controller.discard()
        shared.orders.discard(id)
        controller.obeyKeyboard()
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertFalse(shared.orders.isDiscarded(id), "carried out")
    }

    func testDictationDiscardedLongAgoCannotBeRestored() async throws {
        try await dictateForLong()
        microphone.onPaused(true)
        shared.orders.discard(dictation.state.id!, now: .now - 60)
        controller.obeyKeyboard()
        XCTAssertEqual(dictation.state, DictationState())
    }

    func testDeletingEverythingIncludesWhatWasDiscarded() async throws {
        try await dictateForLong()
        controller.discard()
        controller.forgetAll(
            recordings: [recordings],
            inbox: NoteInbox(folder: sandbox.folder.appending(path: "inbox"))
        )
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertNil(controller.restore())
    }

    func testFailedStartDoesNotEndTheTimeToRestore() async throws {
        try await dictateForLong()
        let id = dictation.state.id
        controller.discard()
        microphone.isBroken = true
        await controller.start()
        XCTAssertEqual(
            dictation.state,
            DictationState(id: id, error: .microphoneFailed, restorableUntil: now + 60)
        )
        await controller.restore()?.value
        XCTAssertEqual(notes.notes.map(\.duration), [5])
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
        shared.orders.discard(UUID())
        NotificationCenter.default.post(name: DarwinNotification.ordered.name, object: nil)
        controller.open(AppURL.finish)
        XCTAssertEqual(dictation.state.phase, .recording)
        shared.orders.discard(dictation.state.id!)
        NotificationCenter.default.post(name: DarwinNotification.ordered.name, object: nil)
        XCTAssertEqual(dictation.state.phase, .idle)
    }

    /// iOS suspends the app during a call, so that it hears of the keyboard's orders only afterwards.
    private func dictateUntilACall() async -> UUID {
        await controller.start()
        microphone.hear()
        microphone.onPaused(true)
        return dictation.state.id!
    }

    func testDiscardedDictationDoesNotGoOnAfterACall() async {
        let wakeUps: [(FakeMicrophone, DictationController) -> Void] = [
            { microphone, _ in microphone.beforeResuming() },
            { _, _ in
                NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            },
            { _, _ in
                NotificationCenter.default.post(name: DarwinNotification.keyboardAppeared.name, object: nil)
            },
            { _, controller in controller.finish() },
        ]
        for wakeUp in wakeUps {
            let id = await dictateUntilACall()
            shared.orders.discard(id, now: .now - 3600)
            wakeUp(microphone, controller)
            XCTAssertEqual(microphone.use, .off)
            XCTAssertEqual(dictation.state, DictationState())
            XCTAssertEqual(recordings.ids, [])
            XCTAssertFalse(shared.orders.isDiscarded(id), "carried out")
        }
        XCTAssertEqual(notes.notes, [])
        await controller.start()
        XCTAssertEqual(dictation.state.phase, .recording, "a later one is not concerned")
    }

    func testDiscardedDictationIsReplacedByTheActionButton() async {
        let id = await dictateUntilACall()
        shared.orders.discard(id)
        let isDone = await controller.toggleFromIntent()
        XCTAssertTrue(isDone)
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertNotEqual(dictation.state.id, id)
    }

    func testDictationFinishedDuringACallIsSavedAfterwards() async throws {
        for (age, appearsByItself) in [(1.0, true), (3600.0, false)] {
            let id = await dictateUntilACall()
            shared.orders.finish(id, for: field, now: .now - age)
            microphone.beforeResuming()
            XCTAssertEqual(microphone.use, .off, "recording does not go on")
            try await wait { dictation.state.phase == .idle }
            XCTAssertEqual(dictation.state.lastNote?.text, "Hello.")
            XCTAssertEqual(shared.pending.take(at: field) != nil, appearsByItself)
            XCTAssertEqual(shared.pending.takeAnywhere() != nil, !appearsByItself)
        }
        XCTAssertEqual(notes.notes.count, 2)
    }

    func testKeyboardTakesBackAStart() async {
        shared.orders.discard(request.id)
        shared.keyboardRequest.leave(request)
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(dictation.state, DictationState())
    }

    func testDeletedNoteLeavesNoText() async throws {
        shared.keyboardRequest.leave(request)
        await controller.open(AppURL.start)?.value
        microphone.hear()
        await controller.finish()?.value
        let note = try XCTUnwrap(dictation.state.lastNote)
        var edited = note
        edited.text = "Changed."
        var other = note
        other.id += 1
        other.text = "Another note."
        controller.forget(other)
        XCTAssertEqual(dictation.state.lastNote, note)
        controller.forget(edited)
        XCTAssertNil(dictation.state.lastNote)
        XCTAssertNil(shared.pending.takeAnywhere())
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
        shared.keyboardRequest.leave(request)
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(controller.startedFromKeyboard)
        microphone.hear()
        XCTAssertNil(controller.open(AppURL.finish), "another app has left no order")
        shared.orders.finish(request.id, for: field)
        await controller.open(AppURL.finish)?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
    }

    /// The keyboard of a copy without the App Group may be unable to leave a mark.
    func testTrustedURLStartsAndFinishes() async {
        let controller = DictationController(
            dictation: dictation,
            packs: packs,
            settings: settings,
            microphone: microphone,
            shared: shared,
            activity: nil,
            trustsURLs: { true },
            isActive: { true }
        )
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        microphone.hear()
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
    }

    func testKeyboardUsedInTheAppItselfLeavesItsFieldOnTheScreen() async {
        _ = controller
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        request.askedAt = .now + 5
        shared.keyboardRequest.leave(request)
        await controller.open(AppURL.start)?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(controller.isForOwnField)
        XCTAssertFalse(controller.startedFromKeyboard)
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
    }

    func testKeyboardUsedInAnotherAppShowsTheWayBack() async {
        _ = controller
        let center = NotificationCenter.default
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        // Asked while the app was away, which it comes back for.
        request.askedAt = .now
        shared.keyboardRequest.leave(request)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await controller.open(AppURL.start)?.value
        XCTAssertTrue(controller.startedFromKeyboard)
        XCTAssertFalse(controller.isForOwnField)
    }

    func testKeyboardIsRememberedUntilTheAppIsActive() async {
        isActive = false
        shared.keyboardRequest.leave(request)
        XCTAssertNil(controller.open(AppURL.start))
        isActive = true
        await controller.takeRequest()?.value
        XCTAssertTrue(controller.startedFromKeyboard)
    }

    func testRequestOfAKeyboardDoesNotColourALaterDictation() async {
        isActive = false
        shared.keyboardRequest.leave(request)
        controller.open(AppURL.start)
        shared.startRequest.leave(request, now: .now - 60)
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
        shared.keyboardRequest.leave(request)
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
        shared.orders.finish(dictation.state.id!, for: keyboard)
        await controller.finish()?.value
        XCTAssertNil(shared.pending.take(at: field), "another keyboard")
        XCTAssertEqual(shared.pending.take(at: keyboard), "Hello.")
        XCTAssertNil(shared.pending.takeAnywhere())
        XCTAssertNotNil(controller.standsByUntil)
    }

    private func dictateFromKeyboard() async {
        shared.keyboardRequest.leave(request)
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
        shared.keyboardRequest.leave(request)
        await controller.takeStandbyRequest()?.value
        XCTAssertEqual(microphone.use, .recording)
        XCTAssertFalse(shared.status.isStandingBy)
        XCTAssertNil(shared.pending.take(at: field), "the text before it was not inserted, and it is too late now")
        microphone.hear()
        await controller.finish()?.value
        XCTAssertEqual(shared.pending.take(at: field), "Hello.")
        XCTAssertEqual(microphone.use, .standby)
    }

    func testOnlyWithoutStandbyIsMusicTurnedDown() async {
        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .standby)
        XCTAssertFalse(microphone.quietsOthers, "it would stay quiet during the standby")

        controller.endStandby()
        settings.update { $0.with(\.standbyMinutes, 0) }
        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertTrue(microphone.quietsOthers)
    }

    func testStandbyEnds() async {
        await dictateFromKeyboard()
        controller.endStandby()
        XCTAssertEqual(microphone.use, .off)
        XCTAssertEqual(shared.status, DictationStatus())
        shared.keyboardRequest.leave(request)
        XCTAssertNil(controller.takeStandbyRequest())

        await dictateFromKeyboard()
        microphone.onPaused(true)
        XCTAssertEqual(microphone.use, .off, "a call ends it")

        settings.update { $0.with(\.standbyMinutes, 0) }
        await dictateFromKeyboard()
        XCTAssertEqual(microphone.use, .off)
    }
}
