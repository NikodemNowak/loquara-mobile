import Foundation
import Observation

/// A dictation that runs inside the keyboard, from the microphone to the text.
@MainActor
@Observable
final class KeyboardDictation {
    private(set) var status = DictationStatus()
    /// Loudness from 0 to 1, `LevelMeter.levelsPerSecond` times a second, newest last. Of a long dictation only the
    /// end.
    var levels: [Float] { history.recent }
    private var history = LevelHistory()
    private(set) var isStarting = false

    /// What was said, once, if the user finished here and the keyboard did not leave since, with the field in which
    /// they did. False if the text has no place there any more, so that it becomes a `PendingText`.
    @ObservationIgnored var onText: (String, UUID?) -> Bool = { _, _ in false }
    /// The microphone does not work here, so the app has to record.
    @ObservationIgnored var onUnavailable: () -> Void = {}
    /// The dictation is no slip, so nobody wants an earlier one back.
    @ObservationIgnored var onWorthKeeping: () -> Void = {}

    private let core: SpeechCore
    private let microphone: KeyboardMicrophone
    private let settings: SettingsStore
    private let shared: SharedState
    private let inbox: NoteInbox
    private let recordings: RecordingFolder
    private let copy: (String) -> Void
    /// How long this keyboard or its successor may take to insert the text.
    private let copyPatience: Duration
    private let recognition: RecognitionGuard
    private let maxSamples: Int
    /// How long the first sound may take before the app records instead.
    private let patience: Duration
    private var waiting: Task<Void, Never>?
    /// How long to go on listening: people tap Done while they still say the last word.
    private let tail: Duration
    private var listening: Task<Void, Never>?
    private var finishing: Task<Void, Never>?
    private let clock: () -> Date
    private let worker = Worker("recognition")
    private var take: Take?
    private var takeID = UUID()
    private var isWorthKeeping = false
    /// What the user may still want back.
    private var discarded: (take: Take, history: LevelHistory)?
    private var forgetting: Task<Void, Never>?
    private var heldOfferRecording: Recording?
    private var foreignCheckID = UUID()
    private var declinedLanguages: Set<String> = []
    private let timeToRestore: @MainActor () -> TimeInterval
    private var silence = SilenceDetector()
    private var languages: [String] = []
    private var isMicrophoneBroken = false
    private var isDismissed = false
    private var document: UUID?

    init(
        core: SpeechCore,
        microphone: KeyboardMicrophone,
        settings: SettingsStore,
        shared: SharedState,
        inbox: NoteInbox,
        recordings: RecordingFolder,
        recognition: RecognitionGuard,
        copy: @escaping (String) -> Void,
        copyPatience: Duration = .seconds(1),
        maxSamples: Int = Take.maxSamples,
        patience: Duration = .seconds(3),
        tail: Duration = .milliseconds(250),
        timeToRestore: @escaping @MainActor () -> TimeInterval = { Discarding.timeToRestore },
        clock: @escaping () -> Date = { .now }
    ) {
        self.core = core
        self.microphone = microphone
        self.settings = settings
        self.shared = shared
        self.inbox = inbox
        self.recordings = recordings
        self.recognition = recognition
        self.copy = copy
        self.copyPatience = copyPatience
        self.maxSamples = maxSamples
        self.patience = patience
        self.tail = tail
        self.timeToRestore = timeToRestore
        self.clock = clock
        microphone.onEvent = { [weak self] in self?.handle($0) }
    }

    /// False when the app has to record instead. `document` is the field that waits for the text.
    func start(in document: UUID? = nil) -> Bool {
        guard status.phase == .idle, !isStarting else { return true }
        clearForeignOffer(deleteFile: true)
        languages = usableLanguages()
        guard !isMicrophoneBroken, recognition.isAllowed, !languages.isEmpty else {
            Diary.note(
                "keyboard: cannot dictate, broken \(isMicrophoneBroken), allowed \(recognition.isAllowed), "
                    + "languages \(languages.count), memory \(MemoryUse.available ?? -1)"
            )
            return false
        }
        // It may be a slip, so the discarded one is not gone yet.
        forgetting?.cancel()
        status = DictationStatus()
        history = LevelHistory()
        silence = SilenceDetector()
        isDismissed = false
        self.document = document
        isStarting = true
        microphone.start()
        waitForSound()
        return true
    }

    /// A web page may fail without a word.
    private func waitForSound() {
        waiting?.cancel()
        waiting = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self else { return }
            guard isStarting || (status.phase == .recording && !silence.hasHeardSound) else { return }
            Diary.note("keyboard: no sound, was starting \(isStarting)")
            giveUp()
        }
    }

    /// `isTapped` when the user wants the text right here, in `document`.
    @discardableResult
    func finish(isTapped: Bool, in document: UUID? = nil) -> Task<Void, Never>? {
        guard status.phase == .recording, let take else { return nil }
        if let document { self.document = document }
        status.phase = .transcribing
        status.advice = nil
        listening = nil
        if isTapped {
            listening = Task { [tail] in _ = try? await Task.sleep(for: tail) }
        } else {
            endRecording()
        }
        let finishing = Task { [listening] in
            if let listening {
                await listening.value
                endRecording()
            }
            await deliver(take, isTapped: isTapped)
        }
        self.finishing = finishing
        return finishing
    }

    private func endRecording() {
        microphone.stop()
        _ = close()
    }

    /// A long recording can be brought back for a moment.
    func discard() {
        guard status.phase == .recording, let take, Discarding.canRestore(recorded: take.recording.duration) else {
            return abandon()
        }
        waiting?.cancel()
        microphone.stop()
        _ = close()
        take.hold()
        recognition.end()
        forgetDiscarded()
        discarded = (take, history)
        status = DictationStatus()
        offerDiscarded()
    }

    /// Gives the user all of the time to restore what they threw away, if there is something.
    private func offerDiscarded() {
        guard status.phase == .idle, !isDismissed, let discarded else { return }
        let seconds = timeToRestore()
        status.id = discarded.take.recording.id
        status.restorableUntil = clock() + seconds
        forgetting?.cancel()
        forgetting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.forgetDiscarded() }
        }
    }

    /// Goes on as if the user had finished the dictation instead of discarding it. Nil if it is gone.
    @discardableResult
    func restore(in document: UUID? = nil) -> Task<Void, Never>? {
        guard status.phase == .idle, !isStarting, let (take, history) = discarded else { return nil }
        discarded = nil
        forgetting?.cancel()
        self.history = history
        self.document = document
        recognition.begin()
        take.restore()
        status = DictationStatus(phase: .transcribing)
        let finishing = Task { await deliver(take, isTapped: true) }
        self.finishing = finishing
        return finishing
    }

    /// Nobody wanted it back.
    func forgetDiscarded() {
        guard let discarded else { return }
        self.discarded = nil
        forgetting?.cancel()
        discarded.take.discard()
        guard status.restorableUntil != nil else { return }
        status.id = nil
        status.restorableUntil = nil
    }

    private func abandon() {
        guard status.phase == .recording || isStarting else { return }
        waiting?.cancel()
        microphone.stop()
        close()?.discard()
        recognition.end()
        isStarting = false
        status = DictationStatus()
        offerDiscarded()
    }

    /// The user chose another language.
    func followLanguages() {
        let chosen = usableLanguages()
        guard let take, !chosen.isEmpty, chosen != languages else { return }
        languages = chosen
        take.reopen(stream(in: chosen))
    }

    /// The keyboard leaves the screen. What was said becomes a note, and text for the keyboard if it is back
    /// soon.
    func dismiss() async {
        isDismissed = true
        clearForeignOffer(deleteFile: true)
        // iOS may suspend the keyboard for long, and the sound with it.
        forgetDiscarded()
        if isStarting { abandon() }
        finish(isTapped: false)
        // Without the screen there is no microphone.
        listening?.cancel()
        await finishing?.value
        if status.phase == .idle { await worker.run { [core] in core.unload() } }
    }

    private func usableLanguages() -> [String] {
        let installed = core.installedPacks()
        return settings.value.activeLanguages.filter { core.catalogue.isReady($0, installed: installed) }
    }

    private func stream(in languages: [String]) -> Take.OpenStream {
        let vocabulary = settings.value.vocabulary
        let languages = shared.likeliestFirst(languages)
        return { [core] spoken in
            let known = languages.filter { $0 == spoken }
            return try core.openStream(languages: known.isEmpty ? languages : known, vocabulary: vocabulary)
        }
    }

    private func handle(_ event: MicrophoneEvent) {
        switch event {
        case .started where isStarting:
            isStarting = false
            begin()
        case .samples(let samples) where status.phase == .recording:
            hear(samples)
        case .samples(let samples):
            // The last word. There is none without a take.
            take?.append(samples)
        case .stopped(let reason):
            Diary.note("keyboard: microphone stopped, \(reason)")
            if isStarting || (status.phase == .recording && !silence.hasHeardSound) {
                giveUp()
            } else {
                finish(isTapped: false)
            }
        default:
            break
        }
    }

    private func begin() {
        recognition.begin()
        isWorthKeeping = false
        let id = UUID()
        takeID = id
        let recording = recordings.begin(now: clock())
        take = Take(
            recording: recording,
            recognition: worker,
            maxSamples: maxSamples,
            openStream: stream(in: languages)
        ) { [weak self] event in
            Task { @MainActor in self?.handle(event, of: id) }
        }
        status = DictationStatus(phase: .recording, id: recording.id, startedAt: clock())
    }

    private func hear(_ samples: [Float]) {
        let heardBefore = silence.hasHeardSound
        silence.hear(samples)
        if silence.hasHeardSound {
            if !heardBefore {
                recognition.microphoneWorks()
                Diary.note("keyboard: hears sound")
            }
            take?.append(samples)
        } else if silence.isSilent {
            Diary.note("keyboard: microphone delivers only silence")
            recognition.microphoneIsSilent()
            giveUp()
        }
    }

    /// Nothing was heard yet, so nothing is lost by starting over in the app.
    private func giveUp() {
        abandon()
        isMicrophoneBroken = true
        onUnavailable()
    }

    /// Events that are still on their way are ignored afterwards.
    private func close() -> Take? {
        defer { take = nil }
        takeID = UUID()
        return take
    }

    private func handle(_ event: Take.Event, of id: UUID) {
        guard id == takeID else { return }
        switch event {
        case .levels(let new):
            history.add(new)
            guard !isWorthKeeping, let take, Discarding.canRestore(recorded: take.recording.duration) else { return }
            isWorthKeeping = true
            forgetDiscarded()
            onWorthKeeping()
        case .text(let phrases, _): if status.phrases != phrases { status.phrases = phrases }
        case .advice(let advice): if status.phase == .recording { status.advice = advice }
        case .room: break
        case .full: finish(isTapped: false)
        }
    }

    private func deliver(_ take: Take, isTapped: Bool) async {
        await finish(take, isTapped: isTapped)
        offerDiscarded()
        await copyIfWaiting()
    }

    /// Clears a keyboard-side foreign-language check or offer and deletes its held recording.
    func clearForeignOffer(deleteFile: Bool, declineCode: String? = nil) {
        foreignCheckID = UUID()
        if let declineCode { declinedLanguages.insert(declineCode) }
        guard let recording = heldOfferRecording else { return }
        heldOfferRecording = nil
        if deleteFile { recording.delete() }
    }

    private func checkForeignLanguage(
        recording: Recording,
        createdAt: Date,
        duration: TimeInterval,
        chosen: [String],
        spoken: [String],
        text: String
    ) {
        clearForeignOffer(deleteFile: true)
        let checkID = UUID()
        foreignCheckID = checkID
        heldOfferRecording = recording
        let limit = min(recording.count, RecordingFolder.maxForeignSamples)
        Task {
            let found = await worker.run { [core] () -> String? in
                // Keep memory low: unload the ASR model before loading language ID.
                core.unload()
                defer { core.unload() }
                let samples = recording.read(from: 0, limit: limit)
                return try? core.foreignLanguage(samples, languages: chosen)
            }
            guard checkID == foreignCheckID, !isDismissed, status.phase == .idle else {
                if checkID == foreignCheckID { clearForeignOffer(deleteFile: true) }
                return
            }
            let hadText = !text.isEmpty
            guard
                let code = found,
                !code.isEmpty,
                settings.value.onboarded,
                let language = core.catalogue.language(code),
                !settings.value.languages.contains(code),
                !declinedLanguages.contains(code)
            else {
                heldOfferRecording = nil
                if hadText {
                    recording.delete()
                } else if Discarding.canRestore(recorded: duration) {
                    recording.setForeign(to: spoken, now: clock())
                } else {
                    recording.delete()
                }
                return
            }
            recording.markOffered()
            let installed = core.installedPacks()
            let bytes = core.catalogue.downloadBytes(for: [code], installed: installed)
            let downloadMB = bytes > 0 ? max(1, Int((bytes + 999_999) / 1_000_000)) : 0
            if !hadText { status.error = nil }
            var offer = ForeignOffer(
                recordingID: recording.id,
                noteID: nil,
                createdAt: createdAt,
                duration: duration,
                code: code,
                languageName: language.sentenceName(),
                downloadMB: downloadMB,
                surface: .keyboard
            )
            offer.fromKeyboard = true
            offer.previousText = text
            shared.foreignOffer = offer
        }
    }

    private func finish(_ take: Take, isTapped: Bool) async {
        let finishedAt = clock()
        let spokenLanguages = languages
        let chosenLanguages = settings.value.languages
        let transcript = try? await take.finish()
        MemoryUse.log("after recognition")
        recognition.end()
        // The recording stays, and the app tries again.
        guard let transcript else { return fail(.recognitionFailed) }
        let canCheckForeign =
            !isDismissed
            && settings.value.onboarded
            && !chosenLanguages.isEmpty
            && recognition.hasEnoughMemory
            && take.recording.count >= 3 * Recording.sampleRate
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, Discarding.canRestore(recorded: take.recording.duration) {
            if canCheckForeign {
                fail(.nothingRecognized)
                checkForeignLanguage(
                    recording: take.recording,
                    createdAt: finishedAt,
                    duration: take.recording.duration,
                    chosen: chosenLanguages,
                    spoken: spokenLanguages,
                    text: ""
                )
            } else {
                // The app tries again when its language is added.
                take.recording.setForeign(to: spokenLanguages)
                fail(.nothingRecognized)
            }
            return
        }
        guard !text.isEmpty else {
            if canCheckForeign {
                fail(.noSpeech)
                checkForeignLanguage(
                    recording: take.recording,
                    createdAt: finishedAt,
                    duration: take.recording.duration,
                    chosen: chosenLanguages,
                    spoken: spokenLanguages,
                    text: ""
                )
            } else {
                take.discard()
                fail(.noSpeech)
            }
            return
        }
        if shared.isDeleted(spokenUntil: finishedAt) {
            take.discard()
            status = DictationStatus()
            return
        }
        let isSaved = inbox.put(
            NoteInbox.Entry(
                text: text,
                createdAt: finishedAt,
                duration: take.recording.duration,
                language: transcript.language,
                trace: VoiceTrace(levels: history.all).bars
            )
        )
        // Otherwise the recording stays, and the app makes the note later.
        if isSaved {
            if canCheckForeign {
                take.recording.markOffered()
                take.cancel()
            } else {
                take.discard()
            }
        }
        shared.lastNote = text
        shared.lastLanguage = transcript.language
        status = DictationStatus(error: isSaved ? nil : .notSaved)
        if !isTapped || isDismissed || !onText(text, document) {
            shared.pending.offer(text, to: TextTarget(document: document), now: clock())
            // This keyboard or its successor may be on the screen again.
            DarwinNotification.stateChanged.post()
        }
        // The app may have deleted everything between the check and the writing. It leaves out the note.
        if shared.isDeleted(spokenUntil: finishedAt) {
            if isSaved, canCheckForeign { take.discard() }
            shared.lastNote = nil
            shared.pending.forgetOffer()
            return
        }
        if isSaved, canCheckForeign {
            checkForeignLanguage(
                recording: take.recording,
                createdAt: finishedAt,
                duration: take.recording.duration,
                chosen: chosenLanguages,
                spoken: spokenLanguages,
                text: text
            )
        }
    }

    /// Text that did not get into its field goes to the clipboard after all.
    private func copyIfWaiting() async {
        guard settings.value.copyNotes, shared.pending.isWaiting(now: clock()) else { return }
        // Off the screen iOS may suspend the keyboard at any time.
        if !isDismissed { try? await Task.sleep(for: copyPatience) }
        if let text = shared.pending.waiting(now: clock()) { copy(text) }
    }

    private func fail(_ error: DictationError) {
        status = DictationStatus(error: error)
    }
}
