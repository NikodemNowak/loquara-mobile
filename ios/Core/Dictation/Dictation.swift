import Foundation
import Observation
import os

struct DictationState: Equatable {
    var phase = DictationPhase.idle
    /// When recording began.
    var startedAt: Date?
    /// Pieces of text recognized so far, in order. They change only when another language is chosen.
    var phrases: [String] = []
    /// Another app or a call holds the microphone; recording goes on afterwards.
    var isPaused = false
    var advice: SoundAdvice?
    /// Why the last dictation failed, until dismissed or the next one starts.
    var error: DictationError?
    /// The note made by the last dictation.
    var lastNote: Note?
}

/// The one dictation of the app, whichever of its parts (screen, keyboard, intent) started it.
@MainActor
@Observable
final class Dictation {
    /// The keyboard shows only the end of a long text.
    private static let sharedPhrases = 10

    private(set) var state = DictationState() {
        didSet { if state != oldValue { publish() } }
    }

    /// The app holds the microphone open for the keyboard.
    var isStandingBy = false {
        didSet { if isStandingBy != oldValue { publish() } }
    }

    /// Loudness of the running recording, `LevelMeter.levelsPerSecond` times a second, newest last.
    private(set) var levels: [Float] = []

    /// Called while recording, many times a second.
    @ObservationIgnored var onSound: (SoundAdvice?) -> Void = { _ in }
    /// The recording cannot get any longer.
    @ObservationIgnored var onFull: () -> Void = {}

    private let core: SpeechCore
    private let packs: LanguagePacks
    private let settings: SettingsStore
    private let notes: NoteStore
    private let shared: SharedState
    private let signal: LiveSignal
    private let recordings: RecordingFolder
    private let copy: (String) -> Void
    private let clock: () -> Date

    /// Apart from downloads, which would keep recognition waiting.
    private let worker = Worker("recognition")
    private var take: Take?
    private var takeID = UUID()
    private var languages: [String] = []
    private var recovered: Take?

    init(
        core: SpeechCore,
        packs: LanguagePacks,
        settings: SettingsStore,
        notes: NoteStore,
        shared: SharedState,
        signal: LiveSignal,
        recordings: RecordingFolder,
        copy: @escaping (String) -> Void,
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
        self.clock = clock
        // If iOS killed the app while it was recording, the keyboard would show that forever.
        shared.status = DictationStatus()
    }

    /// Opens a recording in `languages`. It begins with the first samples given to the returned function.
    func open(_ languages: [String]) -> SampleSink {
        // Recognizing an old recording would keep the new one waiting.
        recovered?.cancel()
        levels = []
        self.languages = languages
        let id = UUID()
        takeID = id
        let take = Take(
            recording: recordings.begin(now: clock()),
            recognition: worker,
            openStream: stream(in: languages)
        ) { [weak self, signal] event in
            if case .levels(let levels) = event { signal.add(levels) }
            Task { @MainActor in self?.handle(event, of: id) }
        }
        self.take = take
        return { take.append($0) }
    }

    func onRecordingStarted() {
        state = DictationState(phase: .recording, startedAt: clock())
    }

    func onPaused(_ isPaused: Bool) {
        if state.phase == .recording { state.isPaused = isPaused }
    }

    func discard() {
        close()?.discard()
        state = DictationState()
    }

    func onTranscribing() {
        state.phase = .transcribing
        state.isPaused = false
        state.advice = nil
    }

    func fail(_ error: DictationError) {
        close()?.discard()
        state = DictationState(error: error)
    }

    func dismissError() {
        if state.error != nil { state.error = nil }
    }

    /// Loads the model early, so that the first words appear sooner.
    func preload() async {
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else { return }
        await worker.run { [core] in core.preload(languages) }
    }

    /// The model takes tens of megabytes and loads again in a fraction of a second.
    func unloadIfIdle() async {
        guard state.phase == .idle, !isStandingBy else { return }
        await worker.run { [core] in core.unload() }
    }

    /// Recognizes the running recording in the languages chosen meanwhile.
    func followLanguages() async {
        let chosen = await packs.usableLanguages()
        guard let take, state.phase == .recording, !chosen.isEmpty, chosen != languages else { return }
        languages = chosen
        take.reopen(stream(in: chosen))
    }

    /// Turns what was recorded into a note.
    func finish() async {
        guard let take = close() else { return fail(.recognitionFailed) }
        let transcript: Transcript
        do {
            transcript = try await take.finish()
        } catch {
            Logger.loquara.error("Recognition failed: \(error)")
            // The recording stays and is tried again at the next launch.
            state = DictationState(error: .recognitionFailed)
            return
        }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            take.discard()
            state = DictationState(error: .noSpeech)
            return
        }
        if settings.value.copyNotes { copy(text) }
        let note = save(
            Note(
                text: text,
                createdAt: clock(),
                duration: take.recording.duration,
                language: transcript.language,
                trace: VoiceTrace(levels: levels)
            ),
            from: take
        )
        shared.pending.offer(text, now: clock())
        state = DictationState(lastNote: note)
    }

    /// Makes notes of recordings that a crash cut off.
    func recover(from folders: [RecordingFolder]) async {
        guard state.phase == .idle, take == nil, recovered == nil else { return }
        for recording in folders.flatMap({ $0.leftovers(now: clock()) }) {
            let languages = await packs.usableLanguages()
            guard state.phase == .idle, take == nil, !languages.isEmpty else { return }
            recording.beginAttempt()
            let take = Take(recording: recording, recognition: worker, openStream: stream(in: languages))
            recovered = take
            defer { recovered = nil }
            do {
                let transcript = try await take.finish()
                let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    take.discard()
                    continue
                }
                _ = save(
                    Note(
                        text: text,
                        createdAt: recording.startedAt,
                        duration: recording.duration,
                        language: transcript.language
                    ),
                    from: take
                )
            } catch is CancellationError {
                return recording.cancelAttempt()
            } catch {
                Logger.loquara.error("A recording could not be recovered: \(error)")
            }
        }
    }

    private func stream(in languages: [String]) -> @Sendable () throws -> SpeechStream {
        let vocabulary = settings.value.vocabulary
        return { [core] in try core.openStream(languages: languages, vocabulary: vocabulary) }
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
            levels += new
            onSound(state.advice)
        case .phrases(let phrases):
            state.phrases = phrases
        case .advice(let advice):
            state.advice = advice
        case .full:
            onFull()
        }
    }

    private func publish() {
        // Alive before the keyboard looks at the status.
        if state.phase != .idle || isStandingBy { signal.startBeating() } else { signal.stopBeating() }
        shared.status = DictationStatus(
            phase: state.phase,
            error: state.error,
            startedAt: state.startedAt,
            phrases: state.phrases.suffix(Self.sharedPhrases),
            isPaused: state.isPaused,
            advice: state.advice,
            isStandingBy: isStandingBy
        )
    }

    private func save(_ note: Note, from take: Take) -> Note {
        do {
            let saved = try notes.add(note)
            take.discard()
            return saved
        } catch {
            // The text still reaches the clipboard and the keyboard, and the recording stays.
            Logger.loquara.error("The note could not be saved: \(String(describing: error))")
            return note
        }
    }
}
