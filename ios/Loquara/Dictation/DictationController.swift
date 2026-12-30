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
    private let isActive: @MainActor () -> Bool
    private let clock: () -> Date
    /// The user gave up while the dictation was starting.
    private var isDiscarded = false
    private var watch = AdviceWatch()
    private var standby: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let startFeedback = UIImpactFeedbackGenerator(style: .medium)

    init(
        dictation: Dictation,
        packs: LanguagePacks,
        settings: SettingsStore,
        microphone: AudioCapture,
        shared: SharedState,
        activity: LiveActivity?,
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
        clock: @escaping () -> Date = { .now }
    ) {
        self.dictation = dictation
        self.packs = packs
        self.settings = settings
        self.microphone = microphone
        self.shared = shared
        self.activity = activity
        self.isActive = isActive
        self.clock = clock
        microphone.onPaused = { [weak self] in self?.onPaused($0) }
        dictation.onSound = { [weak self] in self?.onSound($0) }
        dictation.onFull = { [weak self] in self?.finish() }
        observeRequests()
    }

    private func observeRequests() {
        let center = NotificationCenter.default
        observers = [
            center.observe(UIApplication.didBecomeActiveNotification) { [weak self] _ in self?.onActive() },
            center.observe(DarwinNotification.keyboardAppeared.name) { [weak self] _ in self?.microphone.resume() },
            center.observe(DarwinNotification.startRequested.name) { [weak self] _ in self?.takeStandbyRequest() },
            center.observe(DarwinNotification.finishRequested.name) { [weak self] _ in self?.finish() },
            center.observe(DarwinNotification.discardRequested.name) { [weak self] _ in
                if self?.shared.discardRequest.take() == true { self?.discard() }
            },
        ]
    }

    // MARK: - Requests

    private func onActive() {
        microphone.resume()
        startFeedback.prepare()
        if takeRequest() == nil { microphone.prepare() }
    }

    /// iOS refuses the microphone until the app is active, so earlier requests wait for that.
    @discardableResult
    func takeRequest() -> Task<Void, Never>? {
        guard isActive() else { return nil }
        if let target = shared.startRequest.take() { return Task { await start(for: target) } }
        return shared.toggleRequest.take() ? toggle() : nil
    }

    /// Only a standby can start in the background.
    @discardableResult
    func takeStandbyRequest() -> Task<Void, Never>? {
        guard standsByUntil != nil, let target = shared.keyboardRequest.take() else { return nil }
        return Task { await start(for: target) }
    }

    @discardableResult
    func open(_ url: URL) -> Task<Void, Never>? {
        guard url.scheme == AppURL.start.scheme, url.host() == AppURL.start.host() else { return nil }
        switch url.path() {
        case AppURL.finish.path():
            return finish()
        case AppURL.start.path():
            // Without the keyboard's mark the URL only opens the app.
            guard let target = shared.keyboardRequest.take() else { return nil }
            shared.startRequest.leave(for: target)
            return takeRequest()
        default:
            return nil
        }
    }

    @discardableResult
    func toggle() -> Task<Void, Never>? {
        if dictation.state.phase == .recording { return finish() }
        return Task { await start() }
    }

    /// For intents, which may run in the background. False when only the opened app can go on.
    func toggleFromIntent() async -> Bool {
        if dictation.state.phase == .recording {
            await finish()?.value
            return true
        }
        if dictation.state.phase == .transcribing || isStarting { return true }
        // These need the user.
        guard microphone.isPermitted, await !packs.usableLanguages().isEmpty else { return false }
        if await start() || isDiscarded { return true }
        dictation.dismissError()
        return false
    }

    // MARK: - Dictation

    /// `target` is the field that waits for the text when a keyboard starts.
    @discardableResult
    func start(for target: TextTarget? = nil) async -> Bool {
        guard dictation.state.phase == .idle, !isStarting else { return false }
        let requestedAt = ContinuousClock.now
        isStarting = true
        isDiscarded = false
        standby?.cancel()
        defer { isStarting = false }
        startedFromKeyboard = target != nil
        shared.pending.expect(target)
        // Of an earlier dictation.
        _ = shared.finishRequest.take()
        dictation.dismissError()
        let languages = await packs.usableLanguages()
        guard !languages.isEmpty else {
            return fail(settings.value.languages.isEmpty ? .noLanguage : .languageNotReady)
        }
        if !microphone.isPermitted {
            guard await microphone.requestPermission() else { return fail(.microphoneDenied) }
        }
        if isDiscarded { return abandonStart() }
        // First, because iOS lets an intent record in the background only while a Live Activity shows it.
        await activity?.start()
        let sink = Self.timed(dictation.open(languages), since: requestedAt)
        do {
            try await microphone.start(settings.value.microphone, into: sink)
        } catch {
            if isDiscarded { return abandonStart() }
            activity?.discard()
            return fail(.microphoneFailed)
        }
        if isDiscarded { return abandonStart() }
        watch = AdviceWatch()
        standsByUntil = nil
        dictation.onRecordingStarted()
        startFeedback.impactOccurred()
        return true
    }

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
        // Nobody else gets the text by finishing: it stays with the field where dictation started.
        if let target = shared.finishRequest.take() { shared.pending.expect(target) }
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

    /// Asks the user the first time.
    func requestMicrophone() async -> Bool {
        await microphone.requestPermission()
    }

    /// Keeps the microphone open if the next dictation is likely to come from the keyboard too.
    private func releaseMicrophone() -> Bool {
        let minutes = settings.value.standbyMinutes
        guard minutes > 0, shared.pending.expected != nil, !dictation.state.isPaused else {
            microphone.stop()
            return false
        }
        microphone.standBy()
        standsByUntil = clock() + Double(minutes) * 60
        standby = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { endStandby() }
        }
        return true
    }

    private func onPaused(_ isPaused: Bool) {
        guard dictation.state.phase == .recording else { return endStandby() }
        dictation.onPaused(isPaused)
        Task { await activity?.showPaused(isPaused) }
    }

    private func onSound(_ advice: SoundAdvice?) {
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
        Logger.loquara.notice("\(step, privacy: .public): \(Int(milliseconds), privacy: .public) ms")
    }
}
