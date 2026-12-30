import XCTest

@testable import Loquara

@MainActor
final class DictationTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private var copied: [String] = []
    private let now = Date(timeIntervalSince1970: 5)
    private let twoSeconds = [Float](repeating: 0, count: 2 * SampleBuffer.sampleRate)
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
        copy: { [unowned self] in copied.append($0) },
        clock: { [now] in now }
    )

    override func setUp() async throws {
        await packs.add(["pl", "en"]).value
    }

    func testSpeechBecomesACopiedNote() async {
        core.transcript = Transcript(text: " Cześć. ", language: "pl")
        settings.update { $0.withTerm("Łucja") }
        dictation.onRecordingStarted()
        XCTAssertEqual(shared.status.phase, .recording)
        dictation.onLevel(0.5)
        dictation.onTranscribing()
        await dictation.transcribe(twoSeconds)

        let trace = VoiceTrace(levels: [0.5])
        let note = Note(id: 1, text: "Cześć.", createdAt: now, duration: 2, language: "pl", trace: trace)
        XCTAssertEqual(notes.notes, [note])
        XCTAssertEqual(dictation.state, DictationState(lastNote: note))
        XCTAssertEqual(copied, ["Cześć."])
        XCTAssertEqual(core.heardLanguages, ["pl", "en"])
        XCTAssertEqual(core.heardVocabulary, ["Łucja"])
        XCTAssertEqual(shared.status, DictationStatus())
        XCTAssertNil(shared.pending.take(now: now))
    }

    func testTextForTheKeyboardIsOffered() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        shared.pending.expect(forKeyboard: true)
        await dictation.transcribe(twoSeconds)
        XCTAssertEqual(shared.pending.take(now: now), "Hi.")
    }

    func testCopyingCanBeTurnedOff() async {
        settings.update { $0.with(\.copyNotes, false) }
        core.transcript = Transcript(text: "Hi.", language: "en")
        await dictation.transcribe(twoSeconds)
        XCTAssertEqual(copied, [])
    }

    func testSilenceAndFailuresAreExplainedAndMakeNoNote() async {
        await dictation.transcribe(twoSeconds)
        XCTAssertEqual(dictation.state, DictationState(error: .noSpeech))
        XCTAssertEqual(shared.status.error, .noSpeech)

        core.transcript = nil
        await dictation.transcribe(twoSeconds)
        XCTAssertEqual(dictation.state.error, .recognitionFailed)

        for code in ["pl", "en"] { await packs.remove(code).value }
        await dictation.transcribe(twoSeconds)
        XCTAssertEqual(dictation.state.error, .noLanguage)
        XCTAssertEqual(notes.notes, [])
    }

    func testStateOfAKilledAppIsCleared() {
        shared.status = DictationStatus(phase: .recording)
        _ = dictation
        XCTAssertEqual(shared.status, DictationStatus())
    }

    func testModelIsUnloadedOnlyWhenIdle() async {
        dictation.onRecordingStarted()
        await dictation.unloadIfIdle()
        XCTAssertEqual(core.unloads, 0)
        dictation.onDiscarded()
        await dictation.unloadIfIdle()
        XCTAssertEqual(core.unloads, 1)
    }
}

final class SampleBufferTests: XCTestCase {
    private func append(_ count: Int, to buffer: SampleBuffer) -> SampleBuffer.Outcome {
        [Float](repeating: 1, count: count).withUnsafeBufferPointer(buffer.append)
    }

    func testKeepsSamplesUpToTheLimit() {
        let buffer = SampleBuffer(limit: 250)
        XCTAssertFalse(append(100, to: buffer).isFull)
        XCTAssertFalse(append(100, to: buffer).isFull)
        XCTAssertTrue(append(100, to: buffer).isFull)
        XCTAssertEqual(buffer.drain().count, 250)
        XCTAssertEqual(buffer.drain(), [])
        XCTAssertFalse(append(100, to: buffer).isFull)
    }

    func testMeasuresLoudnessOnceEnoughCame() {
        let buffer = SampleBuffer()
        XCTAssertNil(append(900, to: buffer).level)
        XCTAssertEqual(append(100, to: buffer).level, 1)
        XCTAssertNil(append(900, to: buffer).level)
    }

    func testLoudnessGoesFromSilenceToFullScale() {
        XCTAssertEqual(SampleBuffer.loudness([]), 0)
        XCTAssertEqual(SampleBuffer.loudness([0, 0]), 0)
        XCTAssertEqual(SampleBuffer.loudness([-1, 1]), 1)
    }
}
