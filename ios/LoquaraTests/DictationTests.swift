import XCTest

@testable import Loquara

@MainActor
final class DictationTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private var copied: [String] = []
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private let twoSeconds = [Float](repeating: 0.5, count: 2 * Recording.sampleRate)
    private lazy var signal = LiveSignal(file: sandbox.folder.appending(path: "signal"))
    private lazy var recordings = RecordingFolder(url: sandbox.folder.appending(path: "recordings"))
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
        signal: signal,
        recordings: recordings,
        copy: { [unowned self] in copied.append($0) },
        patience: .zero,
        clock: { [unowned self] in now }
    )

    override func setUp() async throws {
        await packs.add(["pl", "en"]).value
    }

    private func dictate() async {
        let sink = dictation.open(await packs.usableLanguages())
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        dictation.onTranscribing()
        await dictation.finish()
    }

    private var savedRecordings: Int {
        (try? FileManager.default.contentsOfDirectory(atPath: recordings.url.path()).count) ?? 0
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testTextThatCameIntoItsFieldIsNotCopied() async {
        core.transcript = Transcript(text: "Hello.", language: "en")
        let field = TextTarget(document: UUID())
        shared.pending.expect(field)
        await dictate()
        XCTAssertEqual(shared.pending.take(at: field, now: now), "Hello.")
        await dictation.copyIfWaiting()
        XCTAssertEqual(copied, [])
        XCTAssertFalse(dictation.state.isCopied)
    }

    func testTextThatDidNotGetIntoItsFieldIsCopied() async {
        core.transcript = Transcript(text: "Hello.", language: "en")
        shared.pending.expect(TextTarget(document: UUID()))
        await dictate()
        XCTAssertEqual(copied, [])
        for _ in 0..<2 { await dictation.copyIfWaiting() }
        XCTAssertEqual(copied, ["Hello."])
        XCTAssertTrue(dictation.state.isCopied)
        XCTAssertTrue(shared.pending.isWaiting(now: now), "the user can still paste it")
    }

    func testSpeechBecomesACopiedNote() async throws {
        core.transcript = Transcript(text: " Cześć. ", language: "pl")
        settings.update { $0.withTerm("Łucja") }
        let sink = dictation.open(await packs.usableLanguages())
        dictation.onRecordingStarted()
        XCTAssertEqual(shared.status.phase, .recording)
        XCTAssertTrue(signal.isAlive)
        XCTAssertEqual(savedRecordings, 1)
        twoSeconds.withUnsafeBufferPointer(sink)
        try await wait { dictation.levels.count == 60 }
        XCTAssertEqual(signal.levelCount, 60)
        dictation.onTranscribing()
        await dictation.finish()

        let trace = VoiceTrace(levels: dictation.levels)
        let note = Note(id: 1, text: "Cześć.", createdAt: now, duration: 2, language: "pl", trace: trace)
        XCTAssertEqual(notes.notes, [note])
        XCTAssertEqual(dictation.state, DictationState(lastNote: note, isCopied: true))
        XCTAssertEqual(copied, ["Cześć."])
        XCTAssertEqual(core.heardLanguages, ["pl", "en"])
        XCTAssertEqual(core.heardVocabulary, ["Łucja"])
        XCTAssertEqual(shared.status, DictationStatus())
        XCTAssertNil(shared.pending.takeAnywhere(now: now))
        XCTAssertEqual(savedRecordings, 0)
    }

    func testTextForTheKeyboardIsOffered() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        let field = TextTarget(document: UUID())
        shared.pending.expect(field)
        await dictate()
        XCTAssertEqual(shared.pending.take(at: field, now: now), "Hi.")
    }

    func testCopyingCanBeTurnedOff() async {
        settings.update { $0.with(\.copyNotes, false) }
        core.transcript = Transcript(text: "Hi.", language: "en")
        await dictate()
        XCTAssertEqual(copied, [])
    }

    func testSilenceAndFailuresAreExplainedAndMakeNoNote() async {
        await dictate()
        XCTAssertEqual(dictation.state, DictationState(error: .noSpeech))
        XCTAssertEqual(shared.status.error, .noSpeech)

        core.transcript = nil
        await dictate()
        XCTAssertEqual(dictation.state.error, .recognitionFailed)
        XCTAssertEqual(savedRecordings, 1, "tried again at the next launch")

        XCTAssertEqual(notes.notes, [])
    }

    func testWordsAppearWhileSomebodySpeaks() async throws {
        core.stream = { FakeStream(phrases: ["One.", "Two."]) }
        let sink = dictation.open(["pl"])
        dictation.onRecordingStarted()
        [Float](repeating: 0.5, count: Recording.sampleRate / 5).withUnsafeBufferPointer(sink)
        try await wait { dictation.state.phrases == ["One."] }
        XCTAssertEqual(dictation.state.tentative, "Two.")
        [Float](repeating: 0.5, count: Recording.sampleRate / 5).withUnsafeBufferPointer(sink)
        try await wait { dictation.state.phrases == ["One.", "Two."] }
        XCTAssertEqual(shared.status.phrases, ["One.", "Two."])
        await dictation.finish()
        XCTAssertEqual(notes.notes.map(\.text), ["One. Two."])
        XCTAssertEqual(shared.likeliestFirst(["cs", "en", "pl"]), ["en", "cs", "pl"])
    }

    func testPauseReachesTheKeyboard() {
        dictation.onPaused(true)
        XCTAssertFalse(dictation.state.isPaused, "nothing is recorded")
        dictation.onRecordingStarted()
        dictation.onPaused(true)
        XCTAssertTrue(shared.status.isPaused)
        dictation.onTranscribing()
        XCTAssertFalse(shared.status.isPaused)
    }

    func testAnotherLanguageStartsRecognitionOver() async throws {
        core.transcript = Transcript(text: "Hi.", language: "en")
        let sink = dictation.open(["pl", "en"])
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        settings.update { $0.with(\.language, "en") }
        await dictation.followLanguages()
        await dictation.finish()
        XCTAssertEqual(core.heardLanguages, ["en"])
        XCTAssertEqual(core.heardSamples, twoSeconds.count)
    }

    func testDiscardedRecordingIsDeleted() {
        _ = dictation.open(["pl"])
        dictation.onRecordingStarted()
        XCTAssertEqual(savedRecordings, 1)
        dictation.discard()
        XCTAssertEqual(savedRecordings, 0)
        XCTAssertFalse(dictation.state.phase == .recording)
    }

    func testRecordingCutOffByACrashBecomesANote() async {
        let spokenAt = now - 60
        recordings.begin(now: spokenAt).append(twoSeconds)
        core.transcript = Transcript(text: "Saved.", language: "en")
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes, [], "it may still be written to")

        leaveAlone(since: spokenAt)
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes, [Note(id: 1, text: "Saved.", createdAt: spokenAt, duration: 2, language: "en")])
        XCTAssertEqual(savedRecordings, 0)
        XCTAssertEqual(copied, [], "nobody expects it on the clipboard")
        XCTAssertTrue(dictation.state.hasRescued)
        XCTAssertFalse(dictation.state.isRescuing)
        dictation.dismiss()
        XCTAssertFalse(dictation.state.hasRescued)
    }

    func testRecordingThatCannotBeRecognizedStays() async {
        recordings.begin(now: now - 60).append(twoSeconds)
        core.transcript = nil
        for _ in 0..<4 {
            leaveAlone(since: now - 60)
            await dictation.recover(from: [recordings])
        }
        XCTAssertEqual(savedRecordings, 1)
        XCTAssertFalse(dictation.state.hasRescued)
        XCTAssertFalse(dictation.state.isRescuing)
        core.transcript = Transcript(text: "At last.", language: "en")
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes, [], "not at every start")
        now += 25 * 60 * 60
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes.map(\.text), ["At last."])
    }

    func testLongRecordingWithoutAWordIsKeptUntilItsLanguageIsAdded() async throws {
        func speak(for seconds: Int) async {
            let sink = dictation.open(["pl", "en"])
            dictation.onRecordingStarted()
            [Float](repeating: 0.5, count: seconds * Recording.sampleRate).withUnsafeBufferPointer(sink)
            await dictation.finish()
        }
        await speak(for: 4)
        XCTAssertEqual(dictation.state.error, .noSpeech)
        try await wait { !dictation.isCheckingForeign }
        XCTAssertEqual(recordings.ids, [], "a slip")

        await speak(for: 5)
        XCTAssertEqual(dictation.state.error, .nothingRecognized)
        try await wait { !dictation.isCheckingForeign }
        XCTAssertEqual(recordings.ids.count, 1)
        leaveAlone(since: now)
        now += 2 * 24 * 60 * 60
        core.transcript = Transcript(text: "Ahoj.", language: "cs")
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes, [], "the same languages again help nobody")
        await packs.add(["cs"]).value
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes.map(\.text), ["Ahoj."])
        XCTAssertEqual(recordings.ids, [])
    }

    func testRecordingWithoutAWordIsDeletedAfterAMonth() async {
        recordings.begin(now: now - 60).append([Float](repeating: 0.5, count: 6 * Recording.sampleRate))
        leaveAlone(since: now - 60)
        await dictation.recover(from: [recordings])
        XCTAssertEqual(dictation.state.error, .nothingRecognized, "it was cut off")
        now += 29 * 24 * 60 * 60
        await dictation.recover(from: [recordings])
        XCTAssertEqual(recordings.ids.count, 1)
        now += 2 * 24 * 60 * 60
        await dictation.recover(from: [recordings])
        XCTAssertEqual(recordings.ids, [])
    }

    func testNoteThatCannotBeSavedLosesNothing() async throws {
        let file = sandbox.folder.appending(path: "notes.db").path(percentEncoded: false)
        notes = try NoteStore(path: file)
        let disk = try Database(path: file)
        try disk.run("CREATE TRIGGER full BEFORE INSERT ON notes BEGIN SELECT RAISE(FAIL, 'disk is full'); END")
        core.transcript = Transcript(text: "Hi.", language: "en")
        await dictate()
        XCTAssertEqual(dictation.state.error, .notSaved)
        XCTAssertEqual(copied, ["Hi."])
        XCTAssertEqual(notes.notes, [])
        XCTAssertEqual(recordings.ids.count, 1)
        try disk.run("DROP TRIGGER full")
        leaveAlone(since: now)
        now += 60
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes.map(\.text), ["Hi."])
        XCTAssertEqual(recordings.ids, [])
    }

    func testDictationThatEndsByItselfTellsWhy() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        let sink = dictation.open(["en"])
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        await dictation.finish(.limitReached)
        XCTAssertEqual(dictation.state.ending, .limitReached)
        XCTAssertEqual(notes.notes.map(\.text), ["Hi."])
        dictation.dismiss()
        XCTAssertNil(dictation.state.ending)
    }

    func testRecordingFoundInTwoFoldersBecomesOneNote() async {
        recordings.begin(now: now - 60).append(twoSeconds)
        core.transcript = Transcript(text: "Saved.", language: "en")
        leaveAlone(since: now - 60)
        await dictation.recover(from: [recordings, recordings])
        XCTAssertEqual(notes.notes.map(\.text), ["Saved."])
        XCTAssertEqual(savedRecordings, 0)
    }

    private func leaveAlone(since date: Date) {
        for file in try! FileManager.default.contentsOfDirectory(at: recordings.url, includingPropertiesForKeys: nil) {
            try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path())
        }
    }

    func testOrdersOutliveACrash() async {
        let field = TextTarget(document: UUID())
        let thrownAway = recordings.begin(now: now - 60)
        thrownAway.append(twoSeconds)
        shared.orders.discard(thrownAway.id, now: now - 50)
        let finished = recordings.begin(now: now - 40)
        finished.append(twoSeconds)
        shared.orders.finish(finished.id, for: field, now: now - 30)
        leaveAlone(since: now - 30)
        core.transcript = Transcript(text: "Finished.", language: "en")
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes.map(\.createdAt), [now - 40])
        XCTAssertEqual(shared.pending.take(at: field, now: now), "Finished.")
        XCTAssertEqual(savedRecordings, 0)
    }

    func testDictationDiscardedWhileItIsTranscribedMakesNoNote() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        let sink = dictation.open(["en"])
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        shared.orders.discard(dictation.state.id!)
        dictation.onTranscribing()
        await dictation.finish()
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertEqual(notes.notes, [])
        XCTAssertEqual(savedRecordings, 0)
    }

    private lazy var inbox = NoteInbox(folder: sandbox.folder.appending(path: "inbox"))

    func testDeletingEverythingLeavesNothing() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        shared.pending.expect(TextTarget(document: UUID()))
        await dictate()
        shared.lastNote = "Hi."
        inbox.put(NoteInbox.Entry(text: "Hi.", createdAt: now, duration: 1, language: "en", trace: []))
        recordings.begin(now: now - 60).append(twoSeconds)
        leaveAlone(since: now - 60)
        recordings.begin(now: now - 1).append(twoSeconds)

        notes.deleteAll()
        dictation.forgetAll(recordings: [recordings], inbox: inbox)
        XCTAssertNil(dictation.state.lastNote)
        XCTAssertNil(shared.lastNote)
        XCTAssertNil(shared.pending.takeAnywhere(now: now))
        inbox.empty { _ in XCTFail("the keyboard's note is still there") }
        XCTAssertEqual(savedRecordings, 1, "the keyboard may still write to the young one")

        leaveAlone(since: now - 20)
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes, [])
        XCTAssertEqual(savedRecordings, 0)
    }

    func testRecordingRecoveredWhileEverythingIsDeletedMakesNoNote() async {
        recordings.begin(now: now - 60).append(twoSeconds)
        leaveAlone(since: now - 60)
        let transcribing = expectation(description: "transcribing")
        let deleted = DispatchSemaphore(value: 0)
        core.transcript = Transcript(text: "Too late.", language: "en")
        core.duringRecognition = {
            transcribing.fulfill()
            deleted.wait()
        }
        let recovery = Task { await dictation.recover(from: [recordings]) }
        await fulfillment(of: [transcribing], timeout: 10)
        dictation.forgetAll(recordings: [recordings], inbox: inbox)
        deleted.signal()
        await recovery.value
        XCTAssertEqual(notes.notes, [])
        XCTAssertEqual(savedRecordings, 0)
    }

    func testRunningDictationSurvivesDeletingTheOthers() async {
        core.transcript = Transcript(text: "Hi.", language: "en")
        let sink = dictation.open(["en"])
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        leaveAlone(since: now - 60)
        dictation.forgetAll(recordings: [recordings], inbox: inbox)
        XCTAssertEqual(savedRecordings, 1)
        now += 1
        await dictation.finish()
        XCTAssertEqual(notes.notes.map(\.text), ["Hi."])
    }

    func testDictationTranscribedWhileEverythingIsDeletedMakesNoNote() async {
        let transcribing = expectation(description: "transcribing")
        let deleted = DispatchSemaphore(value: 0)
        core.stream = {
            transcribing.fulfill()
            deleted.wait()
            return FakeStream(phrases: ["Too late."])
        }
        let sink = dictation.open(["en"])
        dictation.onRecordingStarted()
        twoSeconds.withUnsafeBufferPointer(sink)
        dictation.onTranscribing()
        let finishing = Task { await dictation.finish() }
        await fulfillment(of: [transcribing], timeout: 10)
        await Task.yield()
        now += 1
        dictation.forgetAll(recordings: [recordings], inbox: inbox)
        deleted.signal()
        await finishing.value
        XCTAssertEqual(notes.notes, [])
        XCTAssertEqual(copied, [])
        XCTAssertEqual(dictation.state, DictationState())
        XCTAssertEqual(savedRecordings, 0)
    }

    func testSpeechAfterDeletingEverythingIsRecovered() async {
        recordings.begin(now: now - 100).append(twoSeconds)
        shared.notesDeletedAt = now - 60
        leaveAlone(since: now - 30)
        core.transcript = Transcript(text: "Still speaking.", language: "en")
        await dictation.recover(from: [recordings])
        XCTAssertEqual(notes.notes.map(\.text), ["Still speaking."])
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
        dictation.discard()
        dictation.isStandingBy = true
        await dictation.unloadIfIdle()
        XCTAssertEqual(core.unloads, 0)
        dictation.isStandingBy = false
        await dictation.unloadIfIdle()
        XCTAssertEqual(core.unloads, 1)
    }
}
