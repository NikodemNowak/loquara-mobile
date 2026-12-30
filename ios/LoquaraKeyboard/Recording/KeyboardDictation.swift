import Foundation
import Observation
import os

/// A dictation that runs inside the keyboard, from the microphone to the text.
@MainActor
@Observable
final class KeyboardDictation {
    /// Longer ones would not fit into the keyboard's memory.
    static let maxSamples = SampleBuffer.sampleRate * 60 * 3
    private static let levelsPerSecond = 30

    private(set) var status = DictationStatus()
    /// Loudness from 0 to 1, about 30 times a second, newest last.
    private(set) var levels: [Float] = []
    private(set) var isStarting = false

    /// What was said, once, unless the keyboard is gone by then.
    @ObservationIgnored var onText: (String) -> Void = { _ in }
    /// The microphone did not start, so the app has to record.
    @ObservationIgnored var onUnavailable: () -> Void = {}

    private let core: SpeechCore
    private let microphone: KeyboardMicrophone
    private let settings: SettingsStore
    private let shared: SharedState
    private let inbox: NoteInbox
    private let copy: (String) -> Void
    private let recognition: RecognitionGuard
    private let clock: () -> Date
    private let worker = Worker("recognition")
    private let buffer: SampleBuffer
    private var languages: [String] = []
    private var isMicrophoneBroken = false
    private var isDismissed = false

    init(
        core: SpeechCore,
        microphone: KeyboardMicrophone,
        settings: SettingsStore,
        shared: SharedState,
        inbox: NoteInbox,
        recognition: RecognitionGuard,
        copy: @escaping (String) -> Void,
        maxSamples: Int = KeyboardDictation.maxSamples,
        clock: @escaping () -> Date = { .now }
    ) {
        self.core = core
        self.microphone = microphone
        self.settings = settings
        self.shared = shared
        self.inbox = inbox
        self.recognition = recognition
        self.copy = copy
        self.clock = clock
        buffer = SampleBuffer(limit: maxSamples, levelsPerSecond: Self.levelsPerSecond)
        microphone.onEvent = { [weak self] in self?.handle($0) }
    }

    /// False when the app has to record instead.
    func start() -> Bool {
        guard status.phase == .idle, !isStarting else { return true }
        let installed = core.installedPacks()
        languages = settings.value.activeLanguages.filter { core.catalogue.isReady($0, installed: installed) }
        guard !isMicrophoneBroken, recognition.isAllowed, !languages.isEmpty else { return false }
        status = DictationStatus()
        levels = []
        isDismissed = false
        isStarting = true
        microphone.start()
        return true
    }

    @discardableResult
    func finish() -> Task<Void, Never>? {
        guard status.phase == .recording else { return nil }
        microphone.stop()
        status.phase = .transcribing
        return Task { await transcribe(buffer.drain()) }
    }

    func discard() {
        guard status.phase == .recording || isStarting else { return }
        microphone.stop()
        _ = buffer.drain()
        isStarting = false
        status = DictationStatus()
    }

    /// The keyboard leaves the screen. What was said still becomes a note.
    func dismiss() async {
        isDismissed = true
        if isStarting { discard() }
        await finish()?.value
        if status.phase == .idle { await worker.run { [core] in core.unload() } }
    }

    private func handle(_ event: MicrophoneEvent) {
        switch event {
        case .started where isStarting:
            isStarting = false
            status.phase = .recording
        case .samples(let samples) where status.phase == .recording:
            let outcome = samples.withUnsafeBufferPointer(buffer.append)
            if let level = outcome.level { levels.append(level) }
            if outcome.isFull { finish() }
        case .stopped(let reason):
            Logger.loquara.error("The keyboard's microphone stopped: \(reason, privacy: .public)")
            if isStarting {
                isStarting = false
                isMicrophoneBroken = true
                onUnavailable()
            } else {
                finish()
            }
        default:
            break
        }
    }

    private func transcribe(_ samples: [Float]) async {
        let vocabulary = settings.value.vocabulary
        recognition.begin()
        let transcript = await worker.run { [core, languages] in
            MemoryUse.log("before recognition")
            defer { MemoryUse.log("after recognition") }
            return try? core.transcribe(samples, languages: languages, vocabulary: vocabulary)
        }
        recognition.end()
        guard let transcript else { return fail(.recognitionFailed) }
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail(.noSpeech) }
        inbox.put(
            NoteInbox.Entry(
                text: text,
                createdAt: clock(),
                duration: Double(samples.count) / Double(SampleBuffer.sampleRate),
                language: transcript.language,
                trace: VoiceTrace(levels: levels).bars
            )
        )
        shared.lastNote = text
        if settings.value.copyNotes { copy(text) }
        status = DictationStatus()
        if !isDismissed { onText(text) }
    }

    private func fail(_ error: DictationError) {
        status = DictationStatus(error: error)
    }
}
