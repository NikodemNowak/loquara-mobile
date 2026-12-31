import Observation
import UIKit
import os

/// Starts and finishes dictation on behalf of the screen, the keyboard, the Live Activity and intents.
@MainActor
@Observable
final class DictationController {
    /// Waiting for the permission or the microphone.
    private(set) var isStarting = false

    /// The user should go back to the app they came from.
    private(set) var startedFromKeyboard = false

    /// The microphone stays open until then, so that the keyboard can start without opening the app.
    private(set) var standsByUntil: Date? {
        didSet { dictation.isStandingBy = standsByUntil != nil }
    }

    private let dictation: Dictation
    private let packs: LanguagePacks
    private let microphone: AudioCapture
    private let settings: SettingsStore
    private let shared: SharedState
    private let activity: LiveActivity?
    /// Whether a URL may start the microphone without a mark of the keyboard. Only for copies signed without the
    /// App Group, and only until their keyboard has reached the app in another way.
    private let trustsURLs: @MainActor () -> Bool
    private let isActive: @MainActor () -> Bool
    private let clock: () -> Date
    /// The user gave up while the dictation was starting.
    private var isDiscarded = false
    /// Of the dictation that starts or runs.
    private var id = UUID()
    private var watch = AdviceWatch()
    private var standby: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let startFeedback = UIImpactFeedbackGenerator(style: .medium)
    /// How soon a standby makes way for music.
    private static let standbyCheck: Duration = .seconds(1)

    init(
        dictation: Dictation,
        packs: LanguagePacks,
        settings: SettingsStore,
        microphone: AudioCapture,
        shared: SharedState,
        activity: LiveActivity?,
        trustsURLs: @escaping @MainActor () -> Bool = { false },
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
        clock: @escaping () -> Date = { .now }
    ) {
        self.dictation = dictation
        self.packs = packs
        self.settings = settings
        self.microphone = microphone
        self.shared = shared
        self.activity = activity
        self.trustsURLs = trustsURLs
        self.isActive = isActive
        self.clock = clock
        microphone.onPaused = { [weak self] in self?.onPaused($0) }
        microphone.beforeResuming = { [weak self] in self?.obeyKeyboard() }
        dictation.onSound = { [weak self] in self?.onSound($0) }
        dictation.onFull = { [weak self] in self?.finish() }
        observeRequests()
    }

    private func observeRequests() {
        let center = NotificationCenter.default
        observers = [
            center.observe(UIApplication.didBecomeActiveNotification) { [weak self] _ in self?.onActive() },
            center.observe(DarwinNotification.keyboardAppeared.name) { [weak self] _ in self?.resume() },
            center.observe(DarwinNotification.startRequested.name) { [weak self] _ in self?.takeStandbyRequest() },
            center.observe(DarwinNotification.ordered.name) { [weak self] _ in self?.obeyKeyboard() },
        ]
    }

    // MARK: - Requests

    private func onActive() {
        shared.isMicrophoneAllowed = microphone.isPermitted
        resume()
        startFeedback.prepare()
        if takeRequest() == nil { microphone.prepare() }
    }

    private func resume() {
        obeyKeyboard()
        microphone.resume()
    }

    /// Carries out what the user decided in the keyboard, perhaps while iOS had suspended the app. Nothing
    /// else may go on with the dictation before that.
    @discardableResult
    func obeyKeyboard() -> Task<Void, Never>? {
        guard dictation.state.phase == .recording else { return nil }
        if shared.orders.isDiscarded(id) {
            discard()
            return nil
        }
        return shared.orders.finishTarget(id) == nil ? nil : finish()
    }

    /// iOS refuses the microphone until the app is active, so earlier requests wait for that.
    @discardableResult
    func takeRequest() -> Task<Void, Never>? {
        guard isActive() else { return nil }
        if let request = shared.startRequest.take() { return Task { await start(request) } }
        return shared.toggleRequest.take() ? toggle() : nil
    }

    /// Only a standby can start in the background.
    @discardableResult
    func takeStandbyRequest() -> Task<Void, Never>? {
        guard standsByUntil != nil, let request = shared.keyboardRequest.take() else { return nil }
        return Task { await start(request) }
    }

    @discardableResult
    func open(_ url: URL) -> Task<Void, Never>? {
        guard url.scheme == AppURL.start.scheme, url.host() == AppURL.start.host() else { return nil }
        switch url.path() {
        case AppURL.finish.path():
            // The keyboard opens the app only to wake it.
            return obeyKeyboard()
        case AppURL.start.path():
            // Without the keyboard's mark the URL only opens the app.
            let marked = shared.keyboardRequest.take()
            Diary.note("app: opened by a URL, marked \(marked != nil)")
            guard let request = marked ?? (trustsURLs() ? SharedState.Start(id: UUID(), target: TextTarget()) : nil)
            else { return nil }
            // A keyboard that does not see the running dictation can only ask for another one.
            if marked == nil, dictation.state.phase == .recording { return finish() }
            shared.startRequest.leave(request)
            return takeRequest()
        default:
            return nil
        }
    }

    @discardableResult
    func toggle() -> Task<Void, Never>? {
        if let finishing = obeyKeyboard() { return finishing }
        if dictation.state.phase == .recording { return finish() }
        return Task { await start() }
    }

    /// For intents, which may run in the background. False when only the opened app can go on.
    func toggleFromIntent() async -> Bool {
        if let finishing = obeyKeyboard() {
            await finishing.value
            return true
        }
        if dictation.state.phase == .recording {
            await finish()?.value
            return true
        }
        if dictation.state.phase == .transcribing || isStarting { return true }
        // These need the user.
        guard microphone.isPermitted, await !packs.usableLanguages().isEmpty else { return false }
        if await start() || isAbandoned { return true }
        dictation.dismissError()
        return false
    }

    // MARK: - Dictation

    /// `request` is that of a keyboard, whose field waits for the text.
    @discardableResult
    func start(_ request: SharedState.Start? = nil) async -> Bool {
        guard dictation.state.phase == .idle, !isStarting else { return false }
        let requestedAt = ContinuousClock.now
        isStarting = true
        isDiscarded = false
        id = request?.id ?? UUID()
        standby?.cancel()
        defer { isStarting = false }
        startedFromKeyboard = request != nil
        Diary.note("app: starts, for the keyboard \(request != nil), active \(isActive())")
        shared.pending.expect(request?.target)
        dictation.dismissError()
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else {
            return fail(settings.value.languages.isEmpty ? .noLanguage : .languageNotReady)
        }
        if !microphone.isPermitted {
            guard await requestMicrophone() else { return fail(.microphoneDenied) }
        }
        if isAbandoned { return abandonStart() }
        // First, because iOS lets an intent record in the background only while a Live Activity shows it.
        await activity?.start()
        let sink = Self.timed(dictation.open(languages, id: id), since: requestedAt)
        do {
            try await microphone.start(settings.value.microphone, into: sink)
        } catch {
            if isAbandoned { return abandonStart() }
            activity?.discard()
            return fail(.microphoneFailed)
        }
        if isAbandoned { return abandonStart() }
        watch = AdviceWatch()
        standsByUntil = nil
        dictation.onRecordingStarted()
        startFeedback.impactOccurred()
        return true
    }

    private var isAbandoned: Bool { isDiscarded || shared.orders.isDiscarded(id) }

    private func abandonStart() -> Bool {
        microphone.stop()
        dictation.discard()
        standsByUntil = nil
        activity?.discard()
        return false
    }

    @discardableResult
    func finish() -> Task<Void, Never>? {
        guard dictation.state.phase == .recording else { return nil }
        if shared.orders.isDiscarded(id) {
            discard()
            return nil
        }
        // Without an order the text stays with the field where dictation started.
        if let target = shared.orders.finishTarget(id) { shared.pending.expect(target) }
        let requestedAt = ContinuousClock.now
        // Without the running microphone iOS would suspend the app before it is done.
        let time = BackgroundTask("transcribe")
        let standsBy = releaseMicrophone()
        dictation.onTranscribing()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return Task {
            await activity?.showTranscribing()
            await dictation.finish()
            Self.log("Done to text", since: requestedAt)
            let succeeded = dictation.state.error == nil
            Diary.note("app: finished, error \(dictation.state.error.map(String.init(describing:)) ?? "none")")
            UINotificationFeedbackGenerator().notificationOccurred(succeeded ? .success : .warning)
            // It may have ended meanwhile.
            if standsBy, let standsByUntil {
                await activity?.showStandby(until: standsByUntil, after: dictation.state)
            } else {
                await activity?.finish(dictation.state)
                if !isActive() { await dictation.unloadIfIdle() }
            }
            time.end()
        }
    }

    /// Also stops a dictation that is only starting, and ends a standby.
    func discard() {
        if isStarting {
            isDiscarded = true
            return
        }
        if dictation.state.phase == .recording {
            microphone.stop()
            dictation.discard()
            activity?.discard()
        } else {
            endStandby()
        }
    }

    func endStandby() {
        guard standsByUntil != nil else { return }
        standby?.cancel()
        standsByUntil = nil
        microphone.stop()
        // While transcribing it still has to show the outcome.
        if dictation.state.phase == .idle { activity?.discard() }
        if !isActive() { Task { await dictation.unloadIfIdle() } }
    }

    /// The note was deleted, so nothing may show its text any more.
    func forget(_ note: Note) {
        shared.pending.forget(note.text)
        if dictation.forget(note) { forgetOutcome() }
    }

    func forgetAll(recordings: [RecordingFolder], inbox: NoteInbox) {
        dictation.forgetAll(recordings: recordings, inbox: inbox)
        forgetOutcome()
    }

    private func forgetOutcome() {
        Task { await activity?.forgetOutcome() }
    }

    /// Asks the user the first time.
    @discardableResult
    func requestMicrophone() async -> Bool {
        let isAllowed = await microphone.requestPermission()
        shared.isMicrophoneAllowed = isAllowed
        return isAllowed
    }

    /// Keeps the microphone open if the next dictation is likely to come from the keyboard too.
    /// Music comes first: iOS gives it its loudness back only when the microphone closes.
    private func releaseMicrophone() -> Bool {
        let minutes = settings.value.standbyMinutes
        guard minutes > 0, shared.pending.expected != nil, !dictation.state.isPaused, !microphone.othersPlay else {
            microphone.stop()
            return false
        }
        microphone.standBy()
        standsByUntil = clock() + Double(minutes) * 60
        standby = Task {
            let end = ContinuousClock.now + .seconds(minutes * 60)
            while ContinuousClock.now < end, !microphone.othersPlay {
                try? await Task.sleep(for: Self.standbyCheck)
                if Task.isCancelled { return }
            }
            endStandby()
        }
        return true
    }

    private func onPaused(_ isPaused: Bool) {
        guard dictation.state.phase == .recording else { return endStandby() }
        dictation.onPaused(isPaused)
        Task { await activity?.showPaused(isPaused) }
    }

    private func onSound(_ advice: SoundAdvice?) {
        activity?.showVoice(dictation.levels)
        guard settings.value.microphone == .automatic, microphone.usesHeadset else { return }
        if watch.shouldSwitch(advice, now: clock()) { microphone.switchToPhone() }
    }

    private func fail(_ error: DictationError) -> Bool {
        dictation.fail(error)
        endStandby()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        return false
    }

    // MARK: - Speed

    /// Logs how long the user waited for the first sound.
    private nonisolated static func timed(
        _ sink: @escaping SampleSink,
        since start: ContinuousClock.Instant
    ) -> SampleSink {
        let isFirst = OSAllocatedUnfairLock(initialState: true)
        return { samples in
            sink(samples)
            let logs = isFirst.withLock { isFirst in
                defer { isFirst = false }
                return isFirst
            }
            if logs { log("Tap to first sound", since: start) }
        }
    }

    private nonisolated static func log(_ step: String, since start: ContinuousClock.Instant) {
        let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)
        Diary.note("app: \(step), \(Int(milliseconds)) ms")
    }
}
