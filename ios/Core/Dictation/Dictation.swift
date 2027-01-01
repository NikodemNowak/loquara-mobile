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

    private let core: SpeechCore
    private let packs: LanguagePacks
    private let settings: SettingsStore
    private let notes: NoteStore
    private let shared: SharedState
    private let signal: LiveSignal
    private let recordings: RecordingFolder
    private let copy: (String) -> Void
    /// How long the keyboard may take to insert the text.
    private let patience: Duration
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

    init(
        core: SpeechCore,
        packs: LanguagePacks,
        settings: SettingsStore,
        notes: NoteStore,
        shared: SharedState,
        signal: LiveSignal,
        recordings: RecordingFolder,
        copy: @escaping (String) -> Void,
        patience: Duration = .seconds(1),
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
        self.patience = patience
        self.clock = clock
        // If iOS killed the app while it was recording, the keyboard would show that forever.
        shared.status = DictationStatus()
    }

    /// Opens a recording in `languages`. It begins with the first samples given to the returned function.
    func open(_ languages: [String], id: UUID = UUID()) -> SampleSink {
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
        state = DictationState(phase: .recording, id: id, startedAt: clock())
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
            state = DictationState(id: id, restorableUntil: end)
        } else {
            take?.discard()
            state = DictationState()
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
        state = DictationState(phase: .transcribing, id: id, phrases: discarded.phrases)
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
        state = DictationState(error: error)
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
        guard state.phase == .idle, !isStandingBy, discarded == nil else { return }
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
        guard let take = close() else { return fail(.recognitionFailed) }
        let id = take.recording.id
        let spokenLanguages = languages
        let finishedAt = clock()
        let transcript: Transcript
        do {
            transcript = try await take.finish()
        } catch {
            Logger.loquara.error("Recognition failed: \(error)")
            // The recording stays and is tried again when the app is opened.
            state = DictationState(error: .recognitionFailed)
            return
        }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDiscarded = shared.orders.isDiscarded(id) || shared.isDeleted(spokenUntil: finishedAt)
        guard !isDiscarded else {
            take.discard()
            state = DictationState()
            shared.orders.forget(id)
            return
        }
        guard !text.isEmpty else {
            state = DictationState(error: keep(take.recording, foreignTo: spokenLanguages))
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
            from: take
        )
        shared.pending.offer(text, now: clock())
        state =
            note.map { DictationState(lastNote: $0, isCopied: isCopied, ending: ending) }
            ?? DictationState(error: .notSaved)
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
        let leftovers = folders.flatMap { $0.leftovers(now: clock()) }.filter { seen.insert($0.id).inserted }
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
        recovered?.cancel()
        inbox.deleteAll()
        shared.lastNote = nil
        shared.pending.forgetOffer()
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
        shared.isDeleted(spokenUntil: recording.lastWrittenAt ?? recording.startedAt)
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
            let known = languages.filter { $0 == spoken }
            return try core.openStream(languages: known.isEmpty ? languages : known, vocabulary: vocabulary)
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
    private func save(_ note: Note, from take: Take) -> Note? {
        do {
            let saved = try notes.add(note)
            take.discard()
            shared.orders.forget(take.recording.id)
            return saved
        } catch {
            // The text still reaches the clipboard and the keyboard, and the recording stays.
            Logger.loquara.error("The note could not be saved: \(String(describing: error))")
            return nil
        }
    }
}
