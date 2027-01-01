import XCTest

@MainActor
final class KeyboardDictationTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    private let microphone = FakeMicrophone()
    private let core = FakeCore()
    private let field = TextTarget(document: UUID())
    private var inserted: [String] = []
    private var copied: [String] = []
    private var appRequests = 0
    private var memory: Int?
    private var timeToRestore: TimeInterval = 60
    private lazy var recordings = RecordingFolder(url: folder.appending(path: "recordings"))
    private lazy var inbox = NoteInbox(folder: folder.appending(path: "inbox"))
    private lazy var dictation = makeDictation()

    private func makeDictation(maxSamples: Int = 16_000) -> KeyboardDictation {
        let settings = SettingsStore(file: folder.appending(path: "settings.json"))
        settings.update { $0.withLanguage("pl") }
        let dictation = KeyboardDictation(
            core: core,
            microphone: microphone,
            settings: settings,
            shared: shared,
            inbox: inbox,
            recordings: recordings,
            recognition: RecognitionGuard(
                defaults: shared.defaults,
                version: "3",
                availableMemory: { [unowned self] in memory }
            ),
            copy: { [unowned self] in copied.append($0) },
            copyPatience: .zero,
            maxSamples: maxSamples,
            timeToRestore: { [unowned self] in timeToRestore },
            clock: { Date(timeIntervalSince1970: 5) }
        )
        dictation.onText = { [unowned self] text, _ in
            inserted.append(text)
            return true
        }
        dictation.onUnavailable = { [unowned self] in appRequests += 1 }
        return dictation
    }

    private func takeNotes() -> [String] {
        var texts: [String] = []
        inbox.empty { texts = $0.map(\.text) }
        return texts
    }

    private func record(_ count: Int = 8_000) {
        XCTAssertTrue(dictation.start(in: field.document))
        microphone.onEvent(.started)
        for _ in 0..<(count / 500) { microphone.onEvent(.samples([Float](repeating: 0.25, count: 500))) }
    }

    func testSpeechIsInsertedOnceAndBecomesANote() async throws {
        XCTAssertTrue(dictation.start())
        XCTAssertTrue(dictation.isStarting)
        microphone.onEvent(.started)
        XCTAssertEqual(dictation.status.phase, .recording)
        for _ in 0..<30 { microphone.onEvent(.samples([Float](repeating: 0.25, count: 533))) }
        for _ in 0..<100 where dictation.levels.count < 30 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(dictation.levels.count, 30)
        let task = dictation.finish(isTapped: true)
        XCTAssertEqual(dictation.status.phase, .transcribing)
        XCTAssertNil(dictation.finish(isTapped: true))
        await task?.value
        XCTAssertFalse(microphone.isOn)

        XCTAssertEqual(inserted, ["Cześć."])
        XCTAssertEqual(copied, [])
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
        XCTAssertNil(dictation.finish(isTapped: true))
        XCTAssertEqual(takeNotes(), [])
        record(500)
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(core.heard, 500)
    }

    private func recordForLong() async throws {
        dictation = makeDictation(maxSamples: 160_000)
        record(80_000)
        for _ in 0..<100 where dictation.levels.count < 150 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(dictation.levels.count, 150)
    }

    func testDiscardedDictationCanBeRestored() async throws {
        try await recordForLong()
        dictation.discard()
        XCTAssertFalse(microphone.isOn)
        XCTAssertEqual(dictation.status.phase, .idle)
        XCTAssertEqual(dictation.status.restorableUntil, Date(timeIntervalSince1970: 65))
        XCTAssertEqual(recordings.ids, [], "nothing could come back after a crash")
        let restoring = dictation.restore(in: field.document)
        XCTAssertEqual(dictation.status.phase, .transcribing)
        XCTAssertNil(dictation.restore(), "only once")
        await restoring?.value
        XCTAssertEqual(inserted, ["Cześć."])
        XCTAssertEqual(takeNotes(), ["Cześć."])
        XCTAssertEqual(core.heard, 80_000)
        XCTAssertFalse(shared.pending.isWaiting(now: Date(timeIntervalSince1970: 6)))
        XCTAssertEqual(recordings.ids, [])
    }

    func testDiscardedDictationIsGoneAfterAMoment() async throws {
        timeToRestore = 0.05
        try await recordForLong()
        dictation.discard()
        for _ in 0..<100 where dictation.status != DictationStatus() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(dictation.status, DictationStatus())
        XCTAssertNil(dictation.restore())
    }

    func testNextLongDictationReplacesTheDiscardedOne() async throws {
        try await recordForLong()
        dictation.discard()
        record(80_000)
        for _ in 0..<100 where dictation.levels.count < 150 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(dictation.restore(), "not while the user speaks")
        await dictation.finish(isTapped: true)?.value
        XCTAssertNil(dictation.status.restorableUntil)
        XCTAssertNil(dictation.restore())
        XCTAssertEqual(takeNotes(), ["Cześć."])
    }

    func testASlipDoesNotEndTheTimeToRestore() async throws {
        try await recordForLong()
        dictation.discard()
        record(500)
        XCTAssertNil(dictation.status.restorableUntil)
        dictation.discard()
        XCTAssertNotNil(dictation.status.restorableUntil)
        record(500)
        await dictation.finish(isTapped: true)?.value
        XCTAssertNotNil(dictation.status.restorableUntil)
        await dictation.restore(in: field.document)?.value
        XCTAssertEqual(core.heard, 80_000)
        XCTAssertEqual(takeNotes(), ["Cześć.", "Cześć."])
    }

    func testTheLastWordIsStillHeardAfterTheTap() async {
        record(1_000)
        let finishing = dictation.finish(isTapped: true)
        XCTAssertEqual(dictation.status.phase, .transcribing)
        microphone.onEvent(.samples([Float](repeating: 0.25, count: 500)))
        await finishing?.value
        XCTAssertEqual(core.heard, 1_500)
        XCTAssertFalse(microphone.isOn)
    }

    func testLeavingTheScreenAfterTheTapWaitsForTheNote() async {
        record()
        dictation.finish(isTapped: true)
        await dictation.dismiss()
        XCTAssertFalse(microphone.isOn)
        XCTAssertEqual(inserted, [], "there is no field")
        XCTAssertEqual(takeNotes(), ["Cześć."])
        XCTAssertEqual(core.unloads, 1)
    }

    func testTextThatCameIntoItsFieldIsNotCopied() async {
        record()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(inserted, ["Cześć."])
        XCTAssertEqual(copied, [])
    }

    func testTheSoundStaysWhenTheNoteCannotBeSaved() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Stands in for a phone without space.
        try Data().write(to: inbox.folder)
        record()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(inserted, ["Cześć."])
        XCTAssertEqual(recordings.ids.count, 1, "the app makes the note later")
        XCTAssertEqual(dictation.status.error, .notSaved)
    }

    func testLeavingTheScreenForgetsTheDiscardedOne() async throws {
        try await recordForLong()
        dictation.discard()
        await dictation.dismiss()
        XCTAssertNil(dictation.restore())
        XCTAssertEqual(dictation.status, DictationStatus())
        XCTAssertEqual(takeNotes(), [])
    }

    func testDiscardStopsAStartingMicrophone() {
        XCTAssertTrue(dictation.start())
        dictation.discard()
        XCTAssertFalse(microphone.isOn)
        XCTAssertFalse(dictation.isStarting)
        microphone.onEvent(.started)
        XCTAssertEqual(dictation.status, DictationStatus(), "it answered too late")
        XCTAssertEqual(appRequests, 0)
    }

    func testInterruptionKeepsWhatWasSaid() async throws {
        record()
        microphone.onEvent(.stopped(reason: "interrupted"))
        XCTAssertEqual(dictation.status.phase, .transcribing)
        for _ in 0..<100 where dictation.status.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(inserted, [], "nobody tapped Done")
        XCTAssertEqual(shared.pending.take(at: field, now: Date(timeIntervalSince1970: 6)), "Cześć.")
    }

    func testLeavingTheScreenMakesANoteAndFreesTheModel() async {
        record()
        await dictation.dismiss()
        XCTAssertFalse(microphone.isOn)
        XCTAssertEqual(copied, ["Cześć."])
        XCTAssertEqual(inserted, [], "there is no field")
        let soon = Date(timeIntervalSince1970: 6)
        XCTAssertEqual(shared.pending.take(at: field, now: soon), "Cześć.", "the keyboard may be back")
        XCTAssertEqual(takeNotes(), ["Cześć."])
        XCTAssertEqual(core.unloads, 1)
    }

    func testNotesDeletedWhileTranscribingStayDeleted() async {
        core.whileTranscribing = { [shared] in shared.notesDeletedAt = Date(timeIntervalSince1970: 6) }
        record()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(takeNotes(), [])
        XCTAssertNil(shared.lastNote)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(inserted, [])
        XCTAssertFalse(shared.pending.isWaiting(now: Date(timeIntervalSince1970: 7)))
        XCTAssertEqual(dictation.status, DictationStatus())
    }

    func testNotesDeletedWhileSpeakingDoNotConcernThisOne() async {
        record()
        shared.notesDeletedAt = Date(timeIntervalSince1970: 4)
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(takeNotes(), ["Cześć."])
    }

    func testRecordingEndsAtTheLimit() async throws {
        record(16_500)
        for _ in 0..<100 where microphone.isOn { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotEqual(dictation.status.phase, .recording)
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

    func testAppRecordsWhenTheMicrophoneIsSilent() {
        for attempt in 1...2 {
            dictation = makeDictation()
            XCTAssertTrue(dictation.start())
            microphone.onEvent(.started)
            for _ in 0..<30 { microphone.onEvent(.samples([Float](repeating: 0, count: 533))) }
            XCTAssertEqual(appRequests, attempt)
            XCTAssertFalse(microphone.isOn)
            XCTAssertEqual(dictation.status, DictationStatus())
            XCTAssertFalse(dictation.start())
        }
        dictation = makeDictation()
        XCTAssertFalse(dictation.start(), "it does not work on this phone")
        XCTAssertTrue(RecognitionGuard(defaults: shared.defaults, version: "4").isAllowed)
    }

    func testSilentMicrophoneGetsAnotherChanceTheNextDay() {
        var recognition = RecognitionGuard(defaults: shared.defaults, version: "3", availableMemory: { nil })
        recognition.microphoneIsSilent()
        XCTAssertTrue(recognition.isAllowed)
        recognition.microphoneIsSilent()
        XCTAssertFalse(recognition.isAllowed)
        recognition.clock = { .now + RecognitionGuard.silenceLasts }
        XCTAssertTrue(recognition.isAllowed)
        recognition.microphoneIsSilent()
        XCTAssertFalse(recognition.isAllowed)
    }

    func testMicrophoneThatEndsBeforeAnySoundIsUnavailable() {
        XCTAssertTrue(dictation.start())
        microphone.onEvent(.started)
        microphone.onEvent(.samples([0, 0]))
        microphone.onEvent(.stopped(reason: "interrupted"))
        XCTAssertEqual(appRequests, 1)
        XCTAssertNil(dictation.status.error)
    }

    func testAppRecordsOnceIOSHasEndedTheKeyboardTwice() {
        let recognition = RecognitionGuard(defaults: shared.defaults, version: "3")
        recognition.begin()
        XCTAssertTrue(recognition.isAllowed)
        recognition.begin()
        XCTAssertFalse(dictation.start())
        XCTAssertTrue(RecognitionGuard(defaults: shared.defaults, version: "4").isAllowed)
        RecognitionGuard(defaults: shared.defaults, version: "3").end()
        XCTAssertTrue(dictation.start())
    }

    func testFailuresAreExplained() async {
        core.text = nil
        record()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(dictation.status.error, .recognitionFailed)
        core.text = " "
        record()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(dictation.status.error, .noSpeech)
        XCTAssertEqual(takeNotes(), [])
    }

    func testLongDictationWithoutAWordIsKeptForTheApp() async throws {
        core.text = " "
        try await recordForLong()
        await dictation.finish(isTapped: true)?.value
        XCTAssertEqual(dictation.status.error, .nothingRecognized)
        let kept = try XCTUnwrap(recordings.leftovers(now: .now + 60).first)
        XCTAssertFalse(kept.isWorthTrying(in: ["pl"]))
        XCTAssertTrue(kept.isWorthTrying(in: ["pl", "cs"]))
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

    func testDeletedNotesAreLeftOut() {
        let inbox = NoteInbox(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        for text in ["deleted", "new"] {
            inbox.put(NoteInbox.Entry(text: text, createdAt: .now, duration: 1, language: "pl", trace: []))
        }
        var texts: [String] = []
        inbox.empty(except: { $0.text == "deleted" }, into: { texts = $0.map(\.text) })
        XCTAssertEqual(texts, ["new"])
        inbox.empty { _ in XCTFail("all of them are gone") }
    }
}

@MainActor
final class KeyboardModelTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let shared = SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!)

    func testFollowsADictationInTheApp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = SettingsStore(file: folder.appending(path: "settings.json"))
        let signal = LiveSignal(file: folder.appending(path: "signal"))
        let dictation = KeyboardDictation(
            core: FakeCore(),
            microphone: FakeMicrophone(),
            settings: settings,
            shared: shared,
            inbox: NoteInbox(folder: folder),
            recordings: RecordingFolder(url: folder),
            recognition: RecognitionGuard(defaults: shared.defaults),
            copy: { _ in }
        )
        let model = KeyboardModel(settings: settings, dictation: dictation, shared: shared, signal: signal)
        shared.status = DictationStatus(phase: .recording, phrases: ["Hi."])
        model.refresh()
        XCTAssertEqual(model.status.phase, .idle, "the app was closed while it recorded")

        signal.beat()
        model.refresh()
        XCTAssertEqual(model.status.phrases, ["Hi."])
        model.watch()
        signal.add([0.1, 0.2])
        for _ in 0..<100 where model.levels.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.levels, [0.1, 0.2])
        for _ in 0..<100 where !model.levels.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.levels, [], "nothing new came")

        signal.add([0.3])
        for _ in 0..<100 where model.levels.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.levels, [0.3])
        signal.beat()
        shared.status = DictationStatus(phase: .recording, isPaused: true)
        model.refresh()
        XCTAssertEqual(model.levels, [], "paused")
        signal.add([0.4])
        shared.status = DictationStatus(phase: .recording)
        model.refresh()
        signal.add([0.5])
        for _ in 0..<100 where model.levels.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.levels, [0.5], "only what is heard now")

        signal.beat(at: .now - LiveSignal.patience)
        for _ in 0..<100 where model.status.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.status.phase, .idle)
        model.stopWatching()
    }
}
