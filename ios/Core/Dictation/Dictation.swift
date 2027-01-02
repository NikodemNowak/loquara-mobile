import Foundation
import Observation
import os

struct DictationState: Equatable {
    var phase = DictationPhase.idle
    /// Of the running dictation and its recording.
    var id: UUID?
    /// When recording began.
    var startedAt: Date?
    /// Pieces of text recognized so far, in order. They change only when another language is chosen.
    var phrases: [String] = []
    /// What follows them and may still change, many times a second.
    var tentative = ""
    /// Another app or a call holds the microphone; recording goes on afterwards.
    var isPaused = false
    var advice: SoundAdvice?
    /// Why the last dictation failed, until dismissed or the next one starts.
    var error: DictationError?
    /// The note made by the last dictation.
    var lastNote: Note?
    /// It went to the clipboard by itself.
    var isCopied = false
    /// For how much more sound there is room, once that is little.
    var minutesLeft: Int?
    /// Why the last dictation ended by itself, if it did.
    var ending: Ending?
    /// The text of a recording that was cut off is being finished, ...
    var isRescuing = false
    /// ... and now it is a note.
    var hasRescued = false
    /// Long enough to be brought back if it is discarded now.
    var isWorthRestoring = false
    /// The dictation `id` was discarded and can be brought back until then.
    var restorableUntil: Date?
    /// Question or progress for a spoken language that was not chosen yet.
    var foreignOffer: ForeignOffer?
}

/// The one dictation of the app, whichever of its parts (screen, keyboard, intent) started it.
@MainActor
@Observable
final class Dictation {
    /// The keyboard shows only the end of a long text.
    private static let sharedPhrases = 10

    private(set) var state = DictationState() {
        didSet {
            var old = oldValue
            // Only for the screen of the app.
            old.tentative = state.tentative
            old.minutesLeft = state.minutesLeft
            old.isRescuing = state.isRescuing
            old.hasRescued = state.hasRescued
            old.ending = state.ending
            old.foreignOffer = state.foreignOffer
            if state != old { publish() }
        }
    }

    /// The app holds the microphone open for the keyboard.
    var isStandingBy = false {
        didSet { if isStandingBy != oldValue { publish() } }
    }

    /// Loudness of the running recording, `LevelMeter.levelsPerSecond` times a second, newest last. Of a long one
    /// only the end.
    var levels: [Float] { history.recent }
    private var history = LevelHistory()

    /// Called while recording, many times a second.
    @ObservationIgnored var onSound: (SoundAdvice?) -> Void = { _ in }
    /// The recording cannot get any longer.
    @ObservationIgnored var onFull: (Ending) -> Void = { _ in }
    /// Where a new foreign-language offer should be shown.
    @ObservationIgnored var offerSurface: @MainActor () -> ForeignOffer.Surface = { .app }
    @ObservationIgnored var onOfferChanged: @MainActor (ForeignOffer) -> Void = { _ in }
    @ObservationIgnored var onOfferEnded: @MainActor (ForeignOffer) -> Void = { _ in }
    @ObservationIgnored var onForeignCheckNone: @MainActor () -> Void = {}
    /// A new language is ready and the text was corrected.
    @ObservationIgnored var onCorrected: @MainActor () -> Void = {}

    private let core: SpeechCore
    private let packs: LanguagePacks
    private let settings: SettingsStore
    private let notes: NoteStore
    private let shared: SharedState
    private let signal: LiveSignal
    private let recordings: RecordingFolder
    private let copy: (String) -> Void
    private let copyUser: (String) -> Void
    private let isOnboarded: @MainActor () -> Bool
    /// How long the keyboard may take to insert the text.
    private let patience: Duration
    private let isMobileData: () -> Bool
    private let clock: () -> Date

    /// Apart from downloads, which would keep recognition waiting.
    private let worker = Worker("recognition")
    private var take: Take?
    /// Tells its events from those of earlier ones.
    private var takeID = UUID()
    private var id = UUID()
    /// Survives `take` until the text is there.
    private weak var active: Recording?
    private var languages: [String] = []
    private var recovered: Take?
    /// What the user may still want back, with what was on the screen and where its text belongs.
    private struct Discarded {
        let take: Take
        let phrases: [String]
        let history: LevelHistory
        let target: TextTarget?
    }

    private var discarded: Discarded?
    private var heldOfferRecording: Recording?
    private var checkingNoteID: Int64?
    private var offerCheckID = UUID()
    /// Set while the recording of an accepted offer is read again.
    private var reading: StopFlag?
    /// An accepted job that could not finish is given up after a day.
    private static let jobAge: TimeInterval = 24 * 60 * 60
    /// Not asked again until the app process restarts.
    private var declinedLanguages: Set<String> = []

    /// True while a background foreign-language check is still running for the last dictation.
    var isCheckingForeign: Bool { heldOfferRecording != nil && state.foreignOffer == nil }

    /// Recordings currently held in memory for a foreign-language check or offer.
    var heldOfferIDs: Set<UUID> {
        var ids = Set<UUID>()
        if let id = heldOfferRecording?.id { ids.insert(id) }
        if let id = state.foreignOffer?.recordingID { ids.insert(id) }
        return ids
    }

    init(
        core: SpeechCore,
        packs: LanguagePacks,
        settings: SettingsStore,
        notes: NoteStore,
        shared: SharedState,
        signal: LiveSignal,
        recordings: RecordingFolder,
        copy: @escaping (String) -> Void,
        copyUser: ((String) -> Void)? = nil,
        isOnboarded: @escaping @MainActor () -> Bool = { true },
        patience: Duration = .seconds(1),
        isMobileData: @escaping () -> Bool = { false },
        clock: @escaping () -> Date = { .now }
    ) {
        self.core = core
        self.packs = packs
        self.settings = settings
        self.notes = notes
        self.shared = shared
        self.signal = signal
        self.recordings = recordings
        self.copy = copy
        self.copyUser = copyUser ?? copy
        self.isOnboarded = isOnboarded
        self.patience = patience
        self.isMobileData = isMobileData
        self.clock = clock
        // If iOS killed the app while it was recording, the keyboard would show that forever.
        shared.status = DictationStatus()
        packs.onDownloadChanged = { [weak self] pack, download in
            self?.handleOfferDownload(pack: pack, download: download)
        }
    }

    /// Starts over. A language offer ends only through `endOffer`, so it goes along.
    private func reset(_ new: DictationState) {
        var new = new
        new.foreignOffer = state.foreignOffer
        state = new
    }

    /// Opens a recording in `languages`. It begins with the first samples given to the returned function.
    func open(_ languages: [String], id: UUID = UUID()) -> SampleSink {
        endQuestion()
        // The new words come first; reading again starts over afterwards.
        stopReading()
        // Recognizing an old recording would keep the new one waiting.
        recovered?.cancel()
        history = LevelHistory()
        self.languages = languages
        self.id = id
        let takeID = UUID()
        self.takeID = takeID
        let recording = recordings.begin(id: id, now: clock())
        active = recording
        let take = Take(
            recording: recording,
            recognition: worker,
            openStream: stream(in: languages)
        ) { [weak self, signal] event in
            if case .levels(let levels) = event { signal.add(levels) }
            Task { @MainActor in self?.handle(event, of: takeID) }
        }
        self.take = take
        return { take.append($0) }
    }

    func onRecordingStarted() {
        reset(DictationState(phase: .recording, id: id, startedAt: clock()))
    }

    func onPaused(_ isPaused: Bool) {
        if state.phase == .recording { state.isPaused = isPaused }
    }

    /// With `end` a long recording can be brought back until `forgetDiscarded()`.
    func discard(restorableUntil end: Date? = nil) {
        let phrases = state.phrases
        let take = close()
        if let take, let end, Discarding.canRestore(recorded: take.recording.duration) {
            take.hold()
            forgetDiscarded()
            discarded = Discarded(take: take, phrases: phrases, history: history, target: shared.pending.expected)
            reset(DictationState(id: id, restorableUntil: end))
        } else {
            take?.discard()
            reset(DictationState())
        }
        // Only now, as until then the keyboard needs it to ignore the old state.
        shared.orders.forget(id)
    }

    /// The next dictation begins. It may be a slip, so the discarded one is not gone yet.
    func withdrawOffer() {
        state.id = nil
        state.restorableUntil = nil
    }

    /// The next dictation is over before it was worth much, so the user may still want the discarded one. Returns
    /// its ID.
    func offerAgain(until end: Date) -> UUID? {
        guard state.phase == .idle, let discarded else { return nil }
        id = discarded.take.recording.id
        state.id = id
        state.restorableUntil = end
        return id
    }

    /// Brings the discarded dictation back, as if the user had finished it. False if it is gone.
    func restore() -> Bool {
        guard state.phase == .idle, let discarded else { return false }
        self.discarded = nil
        recovered?.cancel()
        discarded.take.restore()
        take = discarded.take
        active = discarded.take.recording
        id = discarded.take.recording.id
        history = discarded.history
        shared.pending.expect(discarded.target)
        reset(DictationState(phase: .transcribing, id: id, phrases: discarded.phrases))
        return true
    }

    /// Nobody wanted it back. False if there was none.
    @discardableResult
    func forgetDiscarded() -> Bool {
        guard let discarded else { return false }
        self.discarded = nil
        discarded.take.discard()
        shared.orders.forget(discarded.take.recording.id)
        if state.restorableUntil != nil { withdrawOffer() }
        return true
    }

    func onTranscribing() {
        state.phase = .transcribing
        state.isPaused = false
        state.advice = nil
        state.minutesLeft = nil
    }

    func fail(_ error: DictationError) {
        close()?.discard()
        reset(DictationState(error: error))
        readIfFree()
    }

    /// The user has seen what went wrong or came to an end.
    func dismiss() {
        var new = state
        new.error = nil
        new.ending = nil
        new.hasRescued = false
        if new != state { state = new }
    }

    /// Loads the model early, so that the first words appear sooner.
    func preload() async {
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else { return }
        await worker.run { [core] in core.preload(languages) }
    }

    /// The model takes tens of megabytes and loads again in a fraction of a second.
    func unloadIfIdle() async {
        guard state.phase == .idle, !isStandingBy, discarded == nil, heldOfferRecording == nil,
            state.foreignOffer == nil
        else { return }
        await worker.run { [core] in core.unload() }
    }

    /// Recognizes the running recording in the languages chosen meanwhile.
    func followLanguages() async {
        let chosen = await packs.usableLanguages()
        guard let take, state.phase == .recording, !chosen.isEmpty, chosen != languages else { return }
        languages = chosen
        take.reopen(stream(in: chosen))
    }

    /// Turns what was recorded into a note. `ending` tells why, if it was not the user.
    func finish(_ ending: Ending? = nil) async {
        defer { readIfFree() }
        guard let take = close() else { return fail(.recognitionFailed) }
        let id = take.recording.id
        let spokenLanguages = languages
        let chosenLanguages = settings.value.languages
        let wasForKeyboard = shared.pending.expected != nil
        let finishedAt = clock()
        let transcript: Transcript
        do {
            transcript = try await take.finish()
        } catch {
            Logger.loquara.error("Recognition failed: \(error)")
            // The recording stays and is tried again when the app is opened.
            reset(DictationState(error: .recognitionFailed))
            return
        }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDiscarded = shared.orders.isDiscarded(id) || shared.isDeleted(spokenUntil: finishedAt)
        guard !isDiscarded else {
            take.discard()
            reset(DictationState())
            shared.orders.forget(id)
            return
        }
        let canCheckForeign =
            isOnboarded()
            && !chosenLanguages.isEmpty
            && take.recording.count >= Self.minForeignSamples
        guard !text.isEmpty else {
            if canCheckForeign {
                let error: DictationError =
                    Discarding.canRestore(recorded: take.recording.duration) ? .nothingRecognized : .noSpeech
                reset(DictationState(error: error))
                take.cancel()
                checkForeignLanguage(
                    recording: take.recording,
                    note: nil,
                    createdAt: finishedAt,
                    duration: take.recording.duration,
                    chosen: chosenLanguages,
                    spoken: spokenLanguages,
                    wasForKeyboard: wasForKeyboard
                )
            } else {
                reset(DictationState(error: keep(take.recording, foreignTo: spokenLanguages)))
            }
            return
        }
        shared.lastLanguage = transcript.language
        let isCopied = shared.pending.expected == nil && copyByItself(text)
        let note = save(
            Note(
                text: text,
                createdAt: clock(),
                duration: take.recording.duration,
                language: transcript.language,
                trace: VoiceTrace(levels: history.all)
            ),
            from: take,
            keepForForeignCheck: canCheckForeign
        )
        shared.pending.offer(text, now: clock())
        reset(
            note.map { DictationState(lastNote: $0, isCopied: isCopied, ending: ending) }
                ?? DictationState(error: .notSaved)
        )
        if let note, canCheckForeign {
            checkForeignLanguage(
                recording: take.recording,
                note: note,
                createdAt: note.createdAt,
                duration: note.duration,
                chosen: chosenLanguages,
                spoken: spokenLanguages,
                wasForKeyboard: wasForKeyboard
            )
        }
    }

    /// Nothing was recognized. Only a slip is thrown away.
    private func keep(_ recording: Recording, foreignTo languages: [String]) -> DictationError {
        guard Discarding.canRestore(recorded: recording.duration) else {
            delete(recording)
            return .noSpeech
        }
        recording.setForeign(to: languages, now: clock())
        return .nothingRecognized
    }

    /// Text that the keyboard does not insert soon goes to the clipboard after all.
    func copyIfWaiting() async {
        guard let note = state.lastNote, !state.isCopied, isWaiting(note) else { return }
        try? await Task.sleep(for: patience)
        // Another dictation may have ended meanwhile.
        guard state.lastNote == note, isWaiting(note), copyByItself(note.text) else { return }
        state.isCopied = true
    }

    private func isWaiting(_ note: Note) -> Bool {
        settings.value.copyNotes && shared.pending.isWaiting(now: clock())
    }

    private func copyByItself(_ text: String) -> Bool {
        if settings.value.copyNotes { copy(text) }
        return settings.value.copyNotes
    }

    /// Makes notes of recordings that a crash cut off.
    func recover(from folders: [RecordingFolder]) async {
        guard state.phase == .idle, take == nil, recovered == nil else { return }
        defer { shared.orders.forgetOld(except: Set(folders.flatMap(\.ids)), now: clock()) }
        // Without the App Group both folders are the same one, and nobody wants the same note twice.
        var seen = Set<UUID>()
        // Recordings of a question the keyboard shows or of an accepted job are not leftovers.
        let excluded = heldOfferIDs.union(
            [shared.foreignOffer, shared.foreignJob].compactMap { offer in
                offer.flatMap { clock().timeIntervalSince($0.createdAt) < Self.jobAge ? $0.recordingID : nil }
            }
        )
        let leftovers = folders.flatMap { $0.leftovers(now: clock(), excluding: excluded) }
            .filter { seen.insert($0.id).inserted }
        for recording in leftovers {
            let languages = await packs.usableLanguages()
            guard state.phase == .idle, take == nil else { return }
            if isUnwanted(recording) {
                delete(recording)
                continue
            }
            guard !languages.isEmpty else { return }
            guard recording.isWorthTrying(now: clock(), in: languages) else { continue }
            recording.beginAttempt(now: clock())
            let take = Take(recording: recording, recognition: worker, openStream: stream(in: languages))
            recovered = take
            state.isRescuing = true
            defer {
                recovered = nil
                if state.isRescuing { state.isRescuing = false }
            }
            do {
                let transcript = try await take.finish()
                let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                // The user may have deleted everything meanwhile.
                guard !isUnwanted(recording) else {
                    delete(recording)
                    continue
                }
                guard !text.isEmpty else {
                    failRecovery(keep(recording, foreignTo: languages))
                    continue
                }
                if let target = shared.orders.finishTarget(recording.id, now: clock()) {
                    shared.pending.offer(text, to: target, now: clock())
                }
                let note = save(
                    Note(
                        text: text,
                        createdAt: recording.startedAt,
                        duration: recording.duration,
                        language: transcript.language
                    ),
                    from: take
                )
                if note == nil {
                    failRecovery(.notSaved)
                } else if state.phase == .idle {
                    state.hasRescued = true
                }
            } catch is CancellationError {
                return recording.cancelAttempt()
            } catch {
                Logger.loquara.error("A recording could not be recovered: \(error)")
                failRecovery(.recognitionFailed)
            }
        }
    }

    private func failRecovery(_ error: DictationError) {
        if state.phase == .idle { state.error = error }
    }

    /// Forgets the outcome if it is this note. False if it is another one.
    func forget(_ note: Note) -> Bool {
        let offered = [state.foreignOffer?.noteID, state.foreignOffer?.createdNoteID, checkingNoteID]
        if offered.contains(note.id) { endOffer() }
        if let kept = shared.foreignOffer,
            kept.noteID == note.id || kept.createdNoteID == note.id || kept.text == note.text
                || kept.previousText == note.text
        {
            shared.foreignOffer = nil
        }
        // Only to replace words in place, so not worth telling whose they were.
        shared.lastInsertion = nil
        guard let last = state.lastNote, last.id == note.id else { return false }
        // The note may have been edited since.
        shared.pending.forget(last.text)
        state.lastNote = nil
        return true
    }

    /// Deletes every trace of what was said. A dictation in which the user still speaks stays; one that is
    /// being transcribed, here or in the keyboard, ends without a note.
    func forgetAll(recordings folders: [RecordingFolder], inbox: NoteInbox) {
        shared.notesDeletedAt = clock()
        endOffer()
        recovered?.cancel()
        inbox.deleteAll()
        shared.lastNote = nil
        shared.pending.forgetOffer()
        // Also what no offer on the screen stands for any more.
        shared.foreignOffer = nil
        shared.foreignJob = nil
        shared.foreignAnswer = nil
        shared.lastInsertion = nil
        state.lastNote = nil
        deleteUnwanted(in: folders)
        Task {
            // Some files are too young to tell whether the keyboard still writes them.
            try? await Task.sleep(for: .seconds(RecordingFolder.quietTime + 1))
            deleteUnwanted(in: folders)
        }
    }

    private func deleteUnwanted(in folders: [RecordingFolder]) {
        for recording in folders.flatMap({ $0.leftovers(now: clock(), except: active?.id) }) {
            if isUnwanted(recording) { delete(recording) }
        }
    }

    private func isUnwanted(_ recording: Recording) -> Bool {
        recording.isOffered
            || shared.isDeleted(spokenUntil: recording.lastWrittenAt ?? recording.startedAt)
            || shared.orders.isDiscarded(recording.id)
    }

    private func delete(_ recording: Recording) {
        recording.delete()
        shared.orders.forget(recording.id)
    }

    private func stream(in languages: [String]) -> Take.OpenStream {
        let vocabulary = settings.value.vocabulary
        let languages = shared.likeliestFirst(languages)
        return { [core] spoken in
            // Keep all chosen languages so switching works after a restart or recovery too.
            guard let spoken, languages.contains(spoken) else {
                return try core.openStream(languages: languages, vocabulary: vocabulary)
            }
            let ordered = [spoken] + languages.filter { $0 != spoken }
            return try core.openStream(languages: ordered, vocabulary: vocabulary)
        }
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
            if !state.isWorthRestoring, let take, Discarding.canRestore(recorded: take.recording.duration) {
                state.isWorthRestoring = true
                // This one is no slip.
                forgetDiscarded()
            }
            if state.phase == .recording { onSound(state.advice) }
        case .text(let phrases, let tentative):
            var new = state
            new.phrases = phrases
            new.tentative = tentative
            state = new
        case .advice(let advice):
            // After Done the last word is still heard, but there is nothing to do better any more.
            if state.phase == .recording { state.advice = advice }
        case .room(let minutes):
            if state.phase == .recording { state.minutesLeft = minutes }
        case .full(let ending):
            onFull(ending)
        }
    }

    private func publish() {
        // Alive before the keyboard looks at the status.
        let isNeeded = state.phase != .idle || isStandingBy || state.restorableUntil != nil
        if isNeeded { signal.startBeating() } else { signal.stopBeating() }
        shared.status = DictationStatus(
            phase: state.phase,
            id: state.id,
            error: state.error,
            startedAt: state.startedAt,
            phrases: state.phrases.suffix(Self.sharedPhrases),
            isPaused: state.isPaused,
            advice: state.advice,
            isStandingBy: isStandingBy,
            isWorthRestoring: state.isWorthRestoring,
            restorableUntil: state.restorableUntil
        )
    }

    /// Nil when there is no room for it.
    private func save(_ note: Note, from take: Take, keepForForeignCheck: Bool = false) -> Note? {
        do {
            let saved = try notes.add(note)
            if keepForForeignCheck {
                take.recording.markOffered()
                take.cancel()
            } else {
                take.discard()
            }
            shared.orders.forget(take.recording.id)
            return saved
        } catch {
            // The text still reaches the clipboard and the keyboard, and the recording stays.
            Logger.loquara.error("The note could not be saved: \(String(describing: error))")
            return nil
        }
    }

    // MARK: - Foreign language offer

    private static let minForeignSamples = 3 * Recording.sampleRate

    private func checkForeignLanguage(
        recording: Recording,
        note: Note?,
        createdAt: Date,
        duration: TimeInterval,
        chosen: [String],
        spoken: [String],
        wasForKeyboard: Bool
    ) {
        endQuestion()
        // One question at a time: an accepted job goes on.
        guard state.foreignOffer == nil else {
            if note != nil { delete(recording) } else { _ = keep(recording, foreignTo: spoken) }
            onForeignCheckNone()
            return
        }
        let checkID = UUID()
        offerCheckID = checkID
        heldOfferRecording = recording
        checkingNoteID = note?.id
        let limit = min(recording.count, RecordingFolder.maxForeignSamples)
        Task {
            let found = await worker.run { [core] () -> String? in
                let samples = recording.read(from: 0, limit: limit)
                return try? core.foreignLanguage(samples, languages: chosen)
            }
            guard checkID == offerCheckID else { return }
            checkingNoteID = nil
            guard
                let code = found,
                !code.isEmpty,
                isOnboarded(),
                state.phase == .idle,
                state.restorableUntil == nil,
                let language = packs.catalogue.language(code),
                !settings.value.languages.contains(code),
                !declinedLanguages.contains(code)
            else {
                heldOfferRecording = nil
                if note != nil { delete(recording) } else { _ = keep(recording, foreignTo: spoken) }
                onForeignCheckNone()
                return
            }
            recording.markOffered()
            let installed = packs.installed ?? core.installedPacks()
            let bytes = packs.catalogue.downloadBytes(for: [code], installed: installed)
            var offer = ForeignOffer(
                recordingID: recording.id,
                noteID: note?.id,
                createdAt: createdAt,
                duration: duration,
                code: code,
                languageName: language.sentenceName(),
                downloadMB: bytes > 0 ? max(1, Int((bytes + 999_999) / 1_000_000)) : 0,
                surface: wasForKeyboard ? .keyboard : offerSurface()
            )
            offer.previousText = note?.text ?? ""
            offer.previousLanguage = note?.language ?? ""
            offer.fromKeyboard = wasForKeyboard
            offer.isMobileData = offer.downloadMB > 0 && isMobileData()
            // Replace the empty-recognition error message with the offer.
            if note == nil { state.error = nil }
            show(offer)
        }
    }

    /// Puts the offer where it is shown, and keeps an accepted job on disk until it ends.
    private func show(_ offer: ForeignOffer) {
        state.foreignOffer = offer
        shared.foreignJob = offer.isAccepted ? offer : nil
        if offer.surface == .keyboard || (offer.fromKeyboard && offer.step == .done) {
            shared.foreignOffer = offer
        } else if shared.foreignOffer?.recordingID == offer.recordingID {
            shared.foreignOffer = nil
        }
        onOfferChanged(offer)
    }

    func acceptOffer() {
        guard var offer = state.foreignOffer, offer.step == .asking || offer.step == .failed else { return }
        guard let recording = heldOfferRecording else { return endOffer() }
        offer.failure = nil
        offer.needsResume = false
        if offer.acceptedAt == nil { offer.acceptedAt = clock() }
        if !settings.value.languages.contains(offer.code) {
            offer.addedLanguage = true
            packs.add([offer.code])
        } else {
            packs.downloadMissing()
        }
        if packs.isReady(offer.code) {
            startReading(offer, recording: recording)
            return
        }
        offer.step = .downloading
        offer.percent = 0
        show(offer)
    }

    /// No to the question, Cancel for a download, or the cross on the result.
    func declineOffer() {
        guard let offer = state.foreignOffer else { return }
        if offer.step == .asking { declinedLanguages.insert(offer.code) }
        let shouldRemove = offer.addedLanguage && offer.step != .done && offer.step != .reading
        endOffer()
        if shouldRemove { packs.remove(offer.code) }
    }

    func copyOffer() {
        guard var offer = state.foreignOffer, offer.step == .done, !offer.text.isEmpty else { return }
        copyUser(offer.text)
        offer.isCopied = true
        show(offer)
    }

    /// Brings back the text from before the correction.
    func undoOffer() {
        guard let offer = state.foreignOffer, offer.step == .done else { return }
        if let created = offer.createdNoteID, let note = notes.notes.first(where: { $0.id == created }) {
            notes.delete(note.id)
        } else if let noteID = offer.noteID {
            notes.replace(offer.previousText, language: offer.previousLanguage, of: noteID)
        }
        let restored = offer.noteID.flatMap { id in notes.notes.first { $0.id == id } }
        state.lastNote = restored
        shared.lastNote = restored?.text
        endOffer()
    }

    /// Called when iOS is about to suspend the app while downloading for an offer.
    func pauseOfferForSuspension() {
        guard var offer = state.foreignOffer, offer.step == .downloading else { return }
        offer.needsResume = true
        packs.pauseDownload(of: offer.code)
        show(offer)
    }

    /// Continues a download that was paused when iOS suspended the app.
    func resumeOfferIfNeeded() {
        guard var offer = state.foreignOffer, offer.step == .downloading, offer.needsResume else { return }
        offer.needsResume = false
        if packs.isReady(offer.code), let recording = heldOfferRecording {
            startReading(offer, recording: recording)
            return
        }
        show(offer)
        packs.downloadMissing()
    }

    /// Takes up the job that was accepted before the app was closed.
    func restoreForeignJob(from folders: [RecordingFolder]) {
        guard state.foreignOffer == nil, heldOfferRecording == nil, var offer = shared.foreignJob else { return }
        let recording = folders.lazy.compactMap { $0.find(id: offer.recordingID) }.first
        let age = clock().timeIntervalSince(offer.acceptedAt ?? offer.createdAt)
        guard let recording, age < Self.jobAge else {
            recording.map(delete)
            shared.foreignJob = nil
            return
        }
        heldOfferRecording = recording
        offer.needsResume = false
        offer.surface = .app
        if !settings.value.languages.contains(offer.code) { packs.add([offer.code]) }
        if offer.step == .failed {
            show(offer)
            return
        }
        offer.step = .downloading
        show(offer)
        Task {
            _ = await packs.usableLanguages()
            guard state.foreignOffer?.recordingID == offer.recordingID else { return }
            if packs.isReady(offer.code) { startReading(offer, recording: recording) } else { packs.downloadMissing() }
        }
    }

    /// Opens an offer handed off from the keyboard when the user tapped Add.
    func adoptOfferFromKeyboard(_ incoming: ForeignOffer, folders: [RecordingFolder]) {
        var offer = incoming
        offer.surface = .app
        offer.fromKeyboard = true
        if heldOfferRecording?.id == offer.recordingID {
            state.foreignOffer = offer
            acceptOffer()
            return
        }
        endOffer()
        guard let recording = folders.lazy.compactMap({ $0.find(id: offer.recordingID) }).first else { return }
        recording.markOffered()
        heldOfferRecording = recording
        // The keyboard's dictation may have no note here yet.
        if offer.noteID == nil,
            let note = notes.notes.first(where: { abs($0.createdAt.timeIntervalSince(offer.createdAt)) < 5 })
        {
            offer.noteID = note.id
            offer.previousText = note.text
            offer.previousLanguage = note.language
        }
        offer.step = .asking
        state.foreignOffer = offer
        acceptOffer()
    }

    /// Ends a question or a result that nobody accepted: the next dictation takes its place.
    private func endQuestion() {
        if let offer = state.foreignOffer, offer.isAccepted { return }
        endOffer()
    }

    /// Stops any pending check or open offer and deletes its held recording.
    func endOffer() {
        offerCheckID = UUID()
        checkingNoteID = nil
        stopReading()
        if let recording = heldOfferRecording {
            heldOfferRecording = nil
            delete(recording)
        }
        shared.foreignJob = nil
        guard let ended = state.foreignOffer else { return }
        state.foreignOffer = nil
        if shared.foreignOffer?.recordingID == ended.recordingID { shared.foreignOffer = nil }
        onOfferEnded(ended)
    }

    private func handleOfferDownload(pack: String, download: Download?) {
        guard var offer = state.foreignOffer, offer.step == .downloading || offer.step == .offline,
            !offer.needsResume
        else { return }
        guard packs.catalogue.language(offer.code)?.pack == pack else { return }
        switch download {
        case .waiting:
            return
        case .running(let done, let total):
            let percent = total > 0 ? Int(min(100, max(0, done * 100 / total))) : 0
            guard percent != offer.percent || offer.step == .offline else { return }
            offer.step = .downloading
            offer.percent = percent
            show(offer)
        case .failed(.network):
            offer.step = .offline
            show(offer)
        case .failed(let failure):
            offer.step = .failed
            offer.failure = failure.message
            show(offer)
        case nil:
            guard packs.isReady(offer.code), let recording = heldOfferRecording else { return }
            startReading(offer, recording: recording)
        }
    }

    private func startReading(_ initial: ForeignOffer, recording: Recording) {
        var offer = initial
        offer.step = .reading
        offer.percent = 100
        show(offer)
        readIfFree()
    }

    /// Reads the recording again once no dictation needs the engine.
    private func readIfFree() {
        guard let offer = state.foreignOffer, offer.step == .reading, let recording = heldOfferRecording,
            take == nil, reading == nil
        else { return }
        let stop = StopFlag()
        reading = stop
        let vocabulary = settings.value.vocabulary
        Task {
            let usable = await packs.usableLanguages()
            let languages = [offer.code] + usable.filter { $0 != offer.code }
            let result = await worker.run { [core] () -> Result<Transcript, Error> in
                Result {
                    let stream = try core.openStream(languages: languages, vocabulary: vocabulary)
                    var offset = 0
                    let total = recording.count
                    while offset < total, !stop.isSet {
                        let samples = recording.read(from: offset, limit: Recording.sampleRate)
                        if samples.isEmpty { break }
                        offset += samples.count
                        var update = try stream.push(samples)
                        while update.waiting > 5, !stop.isSet {
                            usleep(20_000)
                            update = try stream.push([])
                        }
                    }
                    if stop.isSet { throw CancellationError() }
                    return try stream.finish()
                }
            }
            // A dictation began or the job ended meanwhile.
            guard reading === stop else { return }
            reading = nil
            finishReading(result, of: offer, recording: recording)
        }
    }

    private func stopReading() {
        reading?.set()
        reading = nil
    }

    private func finishReading(_ result: Result<Transcript, Error>, of initial: ForeignOffer, recording: Recording) {
        var offer = state.foreignOffer ?? initial
        guard
            case .success(let transcript) = result,
            case let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else {
            if case .failure(let error) = result { Logger.loquara.error("Re-reading failed: \(error)") }
            // The note stays, and so does the recording to try again.
            offer.step = .failed
            offer.failure = localized("foreign_failed")
            show(offer)
            return
        }
        let language = transcript.language.isEmpty ? offer.code : transcript.language
        shared.lastLanguage = language
        shared.lastNote = text
        let note = offer.noteID.flatMap { id in notes.notes.first { $0.id == id } }
        if let note, note.text == offer.previousText {
            notes.replace(text, language: language, of: note.id)
            state.lastNote = notes.notes.first { $0.id == note.id }
        } else {
            // Edited meanwhile, or there never was one.
            let created = try? notes.add(
                Note(text: text, createdAt: offer.createdAt, duration: offer.duration, language: language)
            )
            offer.createdNoteID = created?.id
            offer.isNewNote = note != nil
            if let created { state.lastNote = created }
        }
        heldOfferRecording = nil
        delete(recording)
        offer.step = .done
        offer.text = text
        offer.isCopied = false
        onCorrected()
        show(offer)
        // The Lock Screen keeps the words only for a moment, so from now on the app has them.
        if offer.surface == .liveActivity {
            offer.surface = .app
            show(offer)
        }
    }

    /// Shows a prepared offer directly (used by Demo screenshots).
    #if DEBUG
        func showDemoOffer(_ offer: ForeignOffer) {
            state.foreignOffer = offer
            onOfferChanged(offer)
        }
    #endif
}

private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    var isSet: Bool { lock.withLock { stopped } }

    func set() {
        lock.withLock { stopped = true }
    }
}
