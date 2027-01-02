import XCTest

@testable import Loquara

@MainActor
final class ForeignOfferTests: XCTestCase {
    private let sandbox = Sandbox()
    private let core = FakeSpeechCore()
    private var copied: [String] = []
    private var userCopied: [String] = []
    private var isOnboarded = true
    private var surface = ForeignOffer.Surface.app
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private lazy var signal = LiveSignal(file: sandbox.folder.appending(path: "signal"))
    private lazy var recordings = RecordingFolder(url: sandbox.folder.appending(path: "recordings"))
    private lazy var shared = SharedState(defaults: sandbox.defaults)
    private lazy var settings = SettingsStore(file: sandbox.settingsFile)
    private lazy var notes = try! NoteStore(path: ":memory:")
    private lazy var packs = LanguagePacks(core: core, settings: settings)
    private lazy var inbox = NoteInbox(folder: sandbox.folder.appending(path: "inbox"))
    private lazy var dictation = makeDictation()

    private func makeDictation() -> Dictation {
        let dictation = Dictation(
            core: core,
            packs: packs,
            settings: settings,
            notes: notes,
            shared: shared,
            signal: signal,
            recordings: recordings,
            copy: { [unowned self] in copied.append($0) },
            copyUser: { [unowned self] in userCopied.append($0) },
            isOnboarded: { [unowned self] in isOnboarded },
            patience: .zero,
            clock: { [unowned self] in now }
        )
        dictation.offerSurface = { [unowned self] in surface }
        return dictation
    }

    override func setUp() async throws {
        await packs.add(["pl", "en"]).value
    }

    private func dictate(seconds: Int = 4, text: String = "Garbled.", language: String = "en") async {
        core.transcript = Transcript(text: text, language: language)
        let sink = dictation.open(await packs.usableLanguages())
        dictation.onRecordingStarted()
        let samples = [Float](repeating: 0.5, count: seconds * Recording.sampleRate)
        samples.withUnsafeBufferPointer(sink)
        dictation.onTranscribing()
        await dictation.finish()
    }

    private var savedRecordings: Int {
        (try? FileManager.default.contentsOfDirectory(atPath: recordings.url.path())
            .filter { $0.hasSuffix(".pcm") }.count) ?? 0
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testOffersForeignLanguageAfterDeliveryAndCapsAtSixtySeconds() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 70)
        // Note is already saved before the background check finishes.
        XCTAssertEqual(notes.notes.count, 1)
        XCTAssertTrue(notes.notes.first?.text.hasPrefix("Garbled.") == true)
        try await wait { dictation.state.foreignOffer != nil }
        let offer = try XCTUnwrap(dictation.state.foreignOffer)
        XCTAssertEqual(offer.code, "de")
        XCTAssertEqual(offer.downloadMB, 35)
        XCTAssertEqual(offer.step, .asking)
        XCTAssertEqual(offer.surface, .app)
        XCTAssertEqual(core.foreignCheckedSamples, 60 * Recording.sampleRate)
        XCTAssertEqual(core.foreignCheckedLanguages, ["pl", "en"])
        XCTAssertEqual(savedRecordings, 1)
    }

    func testAlreadyInstalledPackOffersNoSize() async throws {
        // `cs` shares the already-installed `pl-cs-sk` pack.
        core.foreignLanguageResult = "cs"
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        XCTAssertEqual(dictation.state.foreignOffer?.code, "cs")
        XCTAssertEqual(dictation.state.foreignOffer?.downloadMB, 0)
    }

    func testEmptyRecognitionOfferReplacesErrorAndCreatesNoteOnAccept() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 6, text: "")
        try await wait { dictation.state.foreignOffer != nil }
        XCTAssertNil(dictation.state.error)
        XCTAssertNil(dictation.state.foreignOffer?.noteID)
        XCTAssertEqual(notes.notes, [])

        core.transcript = Transcript(text: "Guten Tag.", language: "de")
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(notes.notes.map(\.text), ["Guten Tag."])
        XCTAssertEqual(notes.notes.map(\.language), ["de"])
        XCTAssertEqual(savedRecordings, 0)
        XCTAssertEqual(copied, [], "corrected text is not auto-copied")

        dictation.copyOffer()
        XCTAssertEqual(userCopied, ["Guten Tag."])
        XCTAssertEqual(dictation.state.foreignOffer?.isCopied, true)
    }

    func testDeclineDeletesRecordingAndSuppressesLanguageOnlyInMemory() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        dictation.declineOffer()
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(savedRecordings, 0)

        await dictate(seconds: 4)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(savedRecordings, 0)

        // New process starts with empty in-memory decline list.
        dictation = makeDictation()
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
    }

    func testAcceptReplacesExistingNoteWithoutAutoCopy() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 4, text: "Wrong text.", language: "en")
        try await wait { dictation.state.foreignOffer != nil }
        let originalID = try XCTUnwrap(notes.notes.first?.id)
        copied.removeAll()

        core.transcript = Transcript(text: "Richtiger Text.", language: "de")
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(notes.notes.count, 1)
        XCTAssertEqual(notes.notes.first?.id, originalID)
        XCTAssertEqual(notes.notes.first?.text, "Richtiger Text.")
        XCTAssertEqual(notes.notes.first?.language, "de")
        XCTAssertEqual(dictation.state.lastNote?.text, "Richtiger Text.")
        XCTAssertEqual(core.heardLanguages?.first, "de")
        XCTAssertEqual(copied, [])
        XCTAssertEqual(savedRecordings, 0)
        XCTAssertTrue(settings.value.languages.contains("de"))
    }

    func testFailedDownloadAllowsRetryAndCancelRemovesLanguage() async throws {
        core.foreignLanguageResult = "de"
        core.downloadFailure = .storage
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }

        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .failed }
        XCTAssertEqual(dictation.state.foreignOffer?.failure, localized("error_storage"))
        XCTAssertEqual(savedRecordings, 1, "kept for retry")

        // Retry succeeds.
        core.downloadFailure = nil
        core.transcript = Transcript(text: "Hallo Welt.", language: "de")
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(notes.notes.first?.text, "Hallo Welt.")
        XCTAssertEqual(savedRecordings, 0)
    }

    func testCancelDuringFailedDownloadRemovesAddedLanguage() async throws {
        core.foreignLanguageResult = "de"
        core.downloadFailure = .storage
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .failed }
        dictation.declineOffer()
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertFalse(settings.value.languages.contains("de"))
        XCTAssertEqual(savedRecordings, 0)
    }

    private func accept(_ text: String = "Richtiger Text.") async throws {
        core.transcript = Transcript(text: text, language: "de")
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .done }
    }

    private func ask(_ text: String = "Wrong text.") async throws {
        core.foreignLanguageResult = "de"
        await dictate(text: text)
        try await wait { dictation.state.foreignOffer != nil }
    }

    func testQuestionStaysUntilAnswered() async throws {
        try await ask()
        now += 60 * 60
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(dictation.state.foreignOffer?.step, .asking)
    }

    func testUndoRestoresTextAndLanguage() async throws {
        try await ask()
        let original = try XCTUnwrap(notes.notes.first)
        try await accept()
        dictation.undoOffer()
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(notes.notes.map(\.text), [original.text])
        XCTAssertEqual(notes.notes.map(\.language), ["en"])
        XCTAssertEqual(dictation.state.lastNote?.text, original.text)
    }

    func testEditedNoteIsKeptAndTheCorrectionIsANewOne() async throws {
        try await ask()
        let id = try XCTUnwrap(notes.notes.first?.id)
        notes.replace("Edited by hand.", language: "en", of: id)
        try await accept()
        XCTAssertEqual(Set(notes.notes.map(\.text)), ["Edited by hand.", "Richtiger Text."])
        XCTAssertEqual(dictation.state.foreignOffer?.isNewNote, true)

        dictation.undoOffer()
        XCTAssertEqual(notes.notes.map(\.text), ["Edited by hand."])
    }

    func testFailedReadingKeepsTheNoteAndCanBeTriedAgain() async throws {
        try await ask()
        let text = notes.notes.first?.text
        core.transcript = nil
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .failed }
        XCTAssertEqual(notes.notes.first?.text, text)
        XCTAssertEqual(savedRecordings, 1)

        try await accept()
        XCTAssertEqual(notes.notes.map(\.text), ["Richtiger Text."])
        XCTAssertEqual(savedRecordings, 0)
    }

    func testNoInternetWaitsForTheConnection() async throws {
        try await ask()
        core.downloadFailure = .network
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .offline }

        core.downloadFailure = nil
        core.transcript = Transcript(text: "Richtiger Text.", language: "de")
        await packs.onConnected()?.value
        try await wait { dictation.state.foreignOffer?.step == .done }
    }

    func testAcceptedJobOutlivesTheNextDictationAndChangesOnlyItsNote() async throws {
        let gate = DispatchSemaphore(value: 0)
        try await ask("First.")
        let first = try XCTUnwrap(notes.notes.first?.id)
        core.duringDownload = { gate.wait() }
        dictation.acceptOffer()
        XCTAssertEqual(dictation.state.foreignOffer?.step, .downloading)

        core.foreignLanguageResult = nil
        await dictate(text: "Second.")
        XCTAssertEqual(dictation.state.foreignOffer?.step, .downloading)
        XCTAssertEqual(shared.foreignJob?.noteID, first)

        core.transcript = Transcript(text: "Erste.", language: "de")
        gate.signal()
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(notes.notes.first { $0.id == first }?.text, "Erste.")
        XCTAssertEqual(notes.notes.count, 2)
        XCTAssertTrue(notes.notes.contains { $0.text.hasPrefix("Second.") })
        XCTAssertNil(shared.foreignJob)
        XCTAssertEqual(savedRecordings, 0)
    }

    func testAcceptedJobIsTakenUpAtTheNextStart() async throws {
        try await ask()
        core.downloadFailure = .network
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .offline }

        // The app was closed and starts again.
        core.downloadFailure = nil
        core.transcript = Transcript(text: "Richtiger Text.", language: "de")
        dictation = makeDictation()
        dictation.restoreForeignJob(from: [recordings])
        await dictation.recover(from: [recordings])
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(notes.notes.map(\.text), ["Richtiger Text."])
        XCTAssertEqual(savedRecordings, 0)
    }

    func testAJobThatIsADayOldIsDropped() async throws {
        try await ask()
        core.downloadFailure = .network
        dictation.acceptOffer()
        try await wait { dictation.state.foreignOffer?.step == .offline }

        now += 25 * 60 * 60
        dictation = makeDictation()
        dictation.restoreForeignJob(from: [recordings])
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertNil(shared.foreignJob)
        XCTAssertEqual(savedRecordings, 0)
    }

    func testReplacesOnlyWhatStandsRightBeforeTheCursor() {
        let field = UUID()
        let inserted = SharedState.Insertion(text: "Guten tak.", document: field)
        XCTAssertTrue(inserted.canBeReplaced(before: "Hi. Guten tak.", selected: nil, in: field))
        XCTAssertFalse(inserted.canBeReplaced(before: "Guten tak. More", selected: nil, in: field))
        XCTAssertFalse(inserted.canBeReplaced(before: "tak.", selected: nil, in: field))
        XCTAssertFalse(inserted.canBeReplaced(before: "Guten tak.", selected: "x", in: field))
        XCTAssertFalse(inserted.canBeReplaced(before: "Guten tak.", selected: nil, in: UUID()))
    }

    func testNextDictationEndsOfferAndDeletesRecording() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        let oldID = try XCTUnwrap(dictation.state.foreignOffer?.recordingID)
        XCTAssertEqual(savedRecordings, 1)

        _ = dictation.open(["en"])
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertFalse(recordings.ids.contains(oldID), "previous offered recording is deleted")
        XCTAssertEqual(recordings.ids.count, 1, "only the new dictation recording remains")
    }

    func testOfferedRecordingIsDeletedOnColdRestartNeverRecovered() async throws {
        let recording = recordings.begin(now: now)
        recording.append([Float](repeating: 0.5, count: 4 * Recording.sampleRate))
        recording.markOffered()
        XCTAssertEqual(savedRecordings, 1)

        // Even before `quietTime`, a cold start deletes offered recordings instead of recovering them.
        await dictation.recover(from: [recordings])
        XCTAssertEqual(savedRecordings, 0)
        XCTAssertEqual(notes.notes, [])
    }

    func testDeleteAllNotesEndsOfferAndDeletesRecording() async throws {
        core.foreignLanguageResult = "de"
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        XCTAssertEqual(savedRecordings, 1)

        notes.deleteAll()
        dictation.forgetAll(recordings: [recordings], inbox: inbox)
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(savedRecordings, 0)
    }

    func testNeverAsksDuringOnboardingOrForChosenLanguage() async throws {
        core.foreignLanguageResult = "de"
        isOnboarded = false
        await dictate(seconds: 4)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(savedRecordings, 0)

        isOnboarded = true
        core.foreignLanguageResult = "en"
        await dictate(seconds: 4)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(dictation.state.foreignOffer)
        XCTAssertEqual(savedRecordings, 0)
    }

    func testSuspensionPausesAndOpeningResumesDownload() async throws {
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "download started")
        core.foreignLanguageResult = "de"
        core.duringDownload = {
            started.fulfill()
            gate.wait()
        }
        surface = .liveActivity
        await dictate(seconds: 4)
        try await wait { dictation.state.foreignOffer != nil }
        dictation.acceptOffer()
        await fulfillment(of: [started], timeout: 5)

        dictation.pauseOfferForSuspension()
        XCTAssertEqual(dictation.state.foreignOffer?.needsResume, true)
        gate.signal()
        XCTAssertEqual(savedRecordings, 1)

        // App comes back to foreground and resumes cleanly.
        core.duringDownload = {}
        core.transcript = Transcript(text: "Wieder da.", language: "de")
        dictation.resumeOfferIfNeeded()
        try await wait { dictation.state.foreignOffer?.step == .done }
        XCTAssertEqual(dictation.state.foreignOffer?.needsResume, false)
        // The Lock Screen shows the words only for a moment, then the app has them.
        XCTAssertEqual(dictation.state.foreignOffer?.surface, .app)
        XCTAssertEqual(notes.notes.first?.text, "Wieder da.")
        XCTAssertEqual(savedRecordings, 0)
    }

    func testContinuesPartsJoinWithSingleSpace() async throws {
        let recording = recordings.begin(now: now)
        let first = TextPart(text: "Cześć.", language: "pl", end: 16_000, continues: true)
        let second = TextPart(text: "Hello.", language: "en", end: 32_000, continues: true)
        recording.add(first)
        recording.add(second)
        recording.append([Float](repeating: 0.5, count: 48_000))
        let rest = FakeStream(phrases: ["Znowu."])
        let take = Take(recording: recording, recognition: Worker("test"), openStream: { _ in rest })
        let transcript = try await take.finish()
        XCTAssertEqual(transcript.text, "Cześć. Hello. Znowu.")
        XCTAssertEqual(transcript.language, "en")
        take.discard()
    }
}
