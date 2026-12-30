import XCTest

@testable import Loquara

@MainActor
private final class FakeMicrophone: AudioCapture {
    var onLevel: (Float) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var isAllowed = true
    var isBroken = false
    private(set) var isRunning = false

    func requestPermission() async -> Bool { isAllowed }

    func start() async throws {
        if isBroken { throw CancellationError() }
        isRunning = true
    }

    func stop() -> [Float] {
        isRunning = false
        return [0.5]
    }
}

@MainActor
final class DictationControllerTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private let microphone = FakeMicrophone()
    private var isActive = true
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
        copy: { _ in }
    )
    private lazy var controller = DictationController(
        dictation: dictation,
        packs: packs,
        settings: settings,
        microphone: microphone,
        shared: shared,
        activity: nil,
        isActive: { [unowned self] in isActive }
    )

    override func setUp() async throws {
        core.transcript = Transcript(text: "Hello.", language: "en")
        await packs.add(["en"]).value
    }

    func testTogglingStartsAndFinishes() async {
        await controller.toggle()?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(microphone.isRunning)
        await controller.toggle()?.value
        XCTAssertFalse(microphone.isRunning)
        XCTAssertEqual(notes.notes.map(\.text), ["Hello."])
        XCTAssertNil(shared.pending.take(), "only the keyboard gets the text inserted")
    }

    func testInterruptionKeepsWhatWasSaid() async throws {
        await controller.start()
        microphone.onEnd()
        XCTAssertEqual(dictation.state.phase, .transcribing)
        for _ in 0..<100 where notes.notes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(notes.notes.count, 1)
    }

    func testDiscardingMakesNoNote() async {
        await controller.start()
        controller.discard()
        XCTAssertFalse(microphone.isRunning)
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertEqual(notes.notes, [])
    }

    func testProblemsAreExplained() async {
        microphone.isAllowed = false
        await controller.start()
        XCTAssertEqual(dictation.state.error, .microphoneDenied)
        microphone.isAllowed = true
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

    func testIntentWaitsUntilTheAppIsActive() async {
        isActive = false
        shared.toggleRequest.leave()
        XCTAssertNil(controller.takeToggleRequest())
        isActive = true
        await controller.takeToggleRequest()?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertNil(controller.takeToggleRequest())
    }

    func testOnlyTheKeyboardMayStartWithAURL() async {
        XCTAssertNil(controller.open(AppURL.toggle), "another app has no mark")
        XCTAssertNil(controller.open(AppURL.open))
        shared.keyboardRequest.leave()
        await controller.open(AppURL.toggle)?.value
        XCTAssertEqual(dictation.state.phase, .recording)
        XCTAssertTrue(controller.startedFromKeyboard)
        await controller.open(AppURL.finish)?.value
        XCTAssertEqual(shared.pending.take(), "Hello.")
    }

    func testKeyboardIsRememberedUntilTheAppIsActive() async {
        isActive = false
        shared.keyboardRequest.leave()
        XCTAssertNil(controller.open(AppURL.toggle))
        isActive = true
        await controller.takeToggleRequest()?.value
        XCTAssertTrue(controller.startedFromKeyboard)
    }
}
