import XCTest

private final class FakeMicrophone: KeyboardMicrophone {
    var onEvent: (MicrophoneEvent) -> Void = { _ in }
    private(set) var isOn = false

    func start() { isOn = true }
    func stop() { isOn = false }
}

private final class FakeCore: SpeechCore, @unchecked Sendable {
    let catalogue = Catalogue(
        languages: [Language(code: "pl", tag: "pl", pack: "pl")],
        packs: [Pack(key: "pl", languages: ["pl"], downloadBytes: 1)],
        sharedDownloadBytes: 0
    )
    var installed: Set<String> = ["pl"]
    var text: String? = " Cześć. "
    private(set) var heard = 0
    private(set) var unloads = 0

    func installedPacks() -> Set<String> { installed }
    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {}
    func remove(_ pack: String) {}
    func preload(_ languages: [String]) {}
    func unload() { unloads += 1 }

    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        heard = samples.count
        guard let text else { throw RecognitionFailure(reason: "broken model") }
        return Transcript(text: text, language: "pl")
    }
}

@MainActor
final class KeyboardDictationTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    private let microphone = FakeMicrophone()
    private let core = FakeCore()
    private var inserted: [String] = []
    private var copied: [String] = []
    private var appRequests = 0
    private var memory: Int?
    private lazy var inbox = NoteInbox(folder: folder.appending(path: "inbox"))
    private lazy var dictation = makeDictation()

    private func makeDictation() -> KeyboardDictation {
        let settings = SettingsStore(file: folder.appending(path: "settings.json"))
        settings.update { $0.withLanguage("pl") }
        let dictation = KeyboardDictation(
            core: core,
            microphone: microphone,
            settings: settings,
            shared: shared,
            inbox: inbox,
            recognition: RecognitionGuard(
                defaults: shared.defaults,
                build: "3",
                availableMemory: { [unowned self] in memory }
            ),
            copy: { [unowned self] in copied.append($0) },
            maxSamples: 16_000,
            clock: { Date(timeIntervalSince1970: 5) }
        )
        dictation.onText = { [unowned self] in inserted.append($0) }
        dictation.onUnavailable = { [unowned self] in appRequests += 1 }
        return dictation
    }

    private func takeNotes() -> [String] {
        var texts: [String] = []
        inbox.empty { texts = $0.map(\.text) }
        return texts
    }

    private func record(_ count: Int = 8_000) {
        XCTAssertTrue(dictation.start())
        microphone.onEvent(.started)
        for _ in 0..<(count / 500) { microphone.onEvent(.samples([Float](repeating: 0.25, count: 500))) }
    }

    func testSpeechIsInsertedOnceAndBecomesANote() async {
        XCTAssertTrue(dictation.start())
        XCTAssertTrue(dictation.isStarting)
        microphone.onEvent(.started)
        XCTAssertEqual(dictation.status.phase, .recording)
        for _ in 0..<30 { microphone.onEvent(.samples([Float](repeating: 0.25, count: 533))) }
        XCTAssertEqual(dictation.levels.count, 30)
        let task = dictation.finish()
        XCTAssertFalse(microphone.isOn)
        XCTAssertEqual(dictation.status.phase, .transcribing)
        XCTAssertNil(dictation.finish())
        await task?.value

        XCTAssertEqual(inserted, ["Cześć."])
        XCTAssertEqual(copied, ["Cześć."])
        XCTAssertEqual(shared.lastNote, "Cześć.")
        XCTAssertEqual(core.heard, 30 * 533)
        XCTAssertEqual(dictation.status, DictationStatus())
        XCTAssertEqual(takeNotes(), ["Cześć."])
        XCTAssertEqual(takeNotes(), [])
    }

    func testDiscardTurnsTheMicrophoneOffAndForgets() async {
        record()
        dictation.discard()
        XCTAssertFalse(microphone.isOn)
        XCTAssertNil(dictation.finish())
        XCTAssertEqual(takeNotes(), [])
        record(500)
        await dictation.finish()?.value
        XCTAssertEqual(core.heard, 500)
    }

    func testInterruptionKeepsWhatWasSaid() async throws {
        record()
        microphone.onEvent(.stopped(reason: "interrupted"))
        XCTAssertEqual(dictation.status.phase, .transcribing)
        for _ in 0..<100 where dictation.status.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(inserted, ["Cześć."])
    }

    func testLeavingTheScreenMakesANoteAndFreesTheModel() async {
        record()
        await dictation.dismiss()
        XCTAssertFalse(microphone.isOn)
        XCTAssertEqual(inserted, [], "the field may be another one by now")
        XCTAssertEqual(takeNotes(), ["Cześć."])
        XCTAssertEqual(core.unloads, 1)
    }

    func testRecordingEndsAtTheLimit() {
        record(16_000)
        XCTAssertEqual(dictation.status.phase, .transcribing)
        XCTAssertFalse(microphone.isOn)
    }

    func testAppRecordsWhenTheMicrophoneDoesNotStart() {
        XCTAssertTrue(dictation.start())
        microphone.onEvent(.stopped(reason: "NotAllowedError"))
        XCTAssertEqual(appRequests, 1)
        XCTAssertFalse(dictation.isStarting)
        XCTAssertFalse(dictation.start())
    }

    func testAppRecordsWithoutAPackOrEnoughMemory() {
        core.installed = []
        XCTAssertFalse(dictation.start())
        core.installed = ["pl"]
        memory = RecognitionGuard.neededMemory - 1
        XCTAssertFalse(dictation.start())
        memory = RecognitionGuard.neededMemory
        XCTAssertTrue(dictation.start())
    }

    func testAppRecordsOnceIOSHasEndedTheKeyboard() {
        RecognitionGuard(defaults: shared.defaults, build: "3").begin()
        XCTAssertFalse(dictation.start())
        XCTAssertTrue(RecognitionGuard(defaults: shared.defaults, build: "4").isAllowed)
        RecognitionGuard(defaults: shared.defaults, build: "3").end()
        XCTAssertTrue(dictation.start())
    }

    func testFailuresAreExplained() async {
        core.text = nil
        record()
        await dictation.finish()?.value
        XCTAssertEqual(dictation.status.error, .recognitionFailed)
        core.text = " "
        record()
        await dictation.finish()?.value
        XCTAssertEqual(dictation.status.error, .noSpeech)
        XCTAssertEqual(takeNotes(), [])
    }
}

final class NoteInboxTests: XCTestCase {
    func testNotesStayUntilTheyAreSaved() {
        let inbox = NoteInbox(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        inbox.put(NoteInbox.Entry(text: "a", createdAt: .now, duration: 1, language: "pl", trace: [1]))
        inbox.empty { _ in throw CancellationError() }
        var texts: [String] = []
        inbox.empty { texts = $0.map(\.text) }
        XCTAssertEqual(texts, ["a"])
        inbox.empty { _ in XCTFail("already taken") }
    }
}
