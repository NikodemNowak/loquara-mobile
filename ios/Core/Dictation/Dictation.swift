import Foundation
import Observation
import os

struct DictationState: Equatable {
    var phase = DictationPhase.idle
    /// When recording began.
    var startedAt: Date?
    /// Pieces of text recognized so far, in order. They do not change once they are here.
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
    private(set) var state = DictationState() {
        didSet { shared.status = DictationStatus(phase: state.phase, error: state.error) }
    }

    /// Loudness of the running recording, newest last.
    private(set) var levels: [Float] = []

    private let core: SpeechCore
    private let packs: LanguagePacks
    private let settings: SettingsStore
    private let notes: NoteStore
    private let shared: SharedState
    private let copy: (String) -> Void
    private let clock: () -> Date

    /// Apart from downloads, which would keep recognition waiting.
    private let worker = Worker("recognition")

    init(
        core: SpeechCore,
        packs: LanguagePacks,
        settings: SettingsStore,
        notes: NoteStore,
        shared: SharedState,
        copy: @escaping (String) -> Void,
        clock: @escaping () -> Date = { .now }
    ) {
        self.core = core
        self.packs = packs
        self.settings = settings
        self.notes = notes
        self.shared = shared
        self.copy = copy
        self.clock = clock
        // If iOS killed the app while it was recording, the keyboard would show that forever.
        shared.status = DictationStatus()
    }

    func onRecordingStarted() {
        levels = []
        state = DictationState(phase: .recording, startedAt: clock())
    }

    func onLevel(_ level: Float) {
        if state.phase == .recording { levels.append(level) }
    }

    func onDiscarded() {
        state = DictationState()
    }

    func onTranscribing() {
        state.phase = .transcribing
    }

    func fail(_ error: DictationError) {
        state = DictationState(error: error)
    }

    func dismissError() {
        if state.error != nil { state.error = nil }
    }

    /// Loads the model while the user speaks, so that they do not wait for it later.
    func prepare() async {
        let languages = await packs.usableLanguages()
        await worker.run { [core] in core.preload(languages) }
    }

    /// The model takes tens of megabytes and loads again in a fraction of a second.
    func unloadIfIdle() async {
        guard state.phase == .idle else { return }
        await worker.run { [core] in core.unload() }
    }

    /// Turns `samples` (16 kHz mono) into a note.
    func transcribe(_ samples: [Float]) async {
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else { return fail(.noLanguage) }
        let vocabulary = settings.value.vocabulary
        let transcript = await worker.run { [core] in
            try? core.transcribe(samples, languages: languages, vocabulary: vocabulary)
        }
        guard let transcript else { return fail(.recognitionFailed) }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail(.noSpeech) }
        if settings.value.copyNotes { copy(text) }
        let note = save(
            Note(
                text: text,
                createdAt: clock(),
                duration: Double(samples.count) / Double(SampleBuffer.sampleRate),
                language: transcript.language,
                trace: VoiceTrace(levels: levels)
            )
        )
        shared.pending.offer(text, noteID: note.id, now: clock())
        state = DictationState(lastNote: note)
    }

    private func save(_ note: Note) -> Note {
        do {
            return try notes.add(note)
        } catch {
            // The text still reaches the clipboard and the keyboard.
            Logger.loquara.error("The note could not be saved: \(String(describing: error))")
            return note
        }
    }
}
