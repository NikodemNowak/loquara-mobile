import Observation
import UIKit

/// Starts and finishes dictation on behalf of the screen, the keyboard, the Live Activity and intents.
@MainActor
@Observable
final class DictationController {
    /// Waiting for the permission or the microphone.
    private(set) var isStarting = false

    /// The user should go back to the app they came from.
    private(set) var startedFromKeyboard = false
    private var isKeyboardAsking = false

    private let dictation: Dictation
    private let packs: LanguagePacks
    private let microphone: AudioCapture
    private let settings: SettingsStore
    private let shared: SharedState
    private let activity: LiveActivity?
    private let isActive: @MainActor () -> Bool
    private var observers: [NSObjectProtocol] = []

    init(
        dictation: Dictation,
        packs: LanguagePacks,
        settings: SettingsStore,
        microphone: AudioCapture,
        shared: SharedState,
        activity: LiveActivity?,
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.dictation = dictation
        self.packs = packs
        self.settings = settings
        self.microphone = microphone
        self.shared = shared
        self.activity = activity
        self.isActive = isActive
        microphone.onLevel = { [weak dictation] in dictation?.onLevel($0) }
        microphone.onEnd = { [weak self] in self?.finish() }
        observeRequests()
    }

    private func observeRequests() {
        let center = NotificationCenter.default
        observers = [
            center.observe(.toggleRequested) { [weak self] _ in self?.takeToggleRequest() },
            center.observe(UIApplication.didBecomeActiveNotification) { [weak self] _ in self?.takeToggleRequest() },
            center.observe(DarwinNotification.finishRequested.name) { [weak self] _ in self?.finish() },
            center.observe(DarwinNotification.discardRequested.name) { [weak self] _ in self?.discard() },
        ]
    }

    /// iOS refuses the microphone until the app is active, so an earlier request waits for that.
    @discardableResult
    func takeToggleRequest() -> Task<Void, Never>? {
        guard isActive(), shared.toggleRequest.take() else { return nil }
        return toggle()
    }

    @discardableResult
    func open(_ url: URL) -> Task<Void, Never>? {
        guard url.scheme == AppURL.toggle.scheme, url.host() == AppURL.toggle.host() else { return nil }
        switch url.path() {
        case AppURL.finish.path():
            return finish()
        case AppURL.toggle.path() where shared.keyboardRequest.take():
            // Without the keyboard's mark the URL only opens the app.
            shared.toggleRequest.leave()
            isKeyboardAsking = dictation.state.phase == .idle
            return takeToggleRequest()
        default:
            return nil
        }
    }

    @discardableResult
    func toggle() -> Task<Void, Never>? {
        if dictation.state.phase == .recording { return finish() }
        return Task { await start() }
    }

    func start() async {
        guard dictation.state.phase == .idle, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        startedFromKeyboard = isKeyboardAsking
        isKeyboardAsking = false
        shared.pending.expect(forKeyboard: startedFromKeyboard)
        dictation.dismissError()
        guard await !packs.usableLanguages().isEmpty else {
            return fail(settings.value.languages.isEmpty ? .noLanguage : .languageNotReady)
        }
        guard await microphone.requestPermission() else { return fail(.microphoneDenied) }
        do {
            try await microphone.start()
        } catch {
            return fail(.microphoneFailed)
        }
        dictation.onRecordingStarted()
        activity?.start()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { await dictation.prepare() }
    }

    @discardableResult
    func finish() -> Task<Void, Never>? {
        guard dictation.state.phase == .recording else { return nil }
        // Without the running microphone iOS would suspend the app before it is done.
        let time = BackgroundTask("transcribe")
        dictation.onTranscribing()
        let samples = microphone.stop()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return Task {
            await activity?.showTranscribing()
            await dictation.transcribe(samples)
            let succeeded = dictation.state.error == nil
            UINotificationFeedbackGenerator().notificationOccurred(succeeded ? .success : .warning)
            await activity?.finish(dictation.state)
            if !isActive() { await dictation.unloadIfIdle() }
            time.end()
        }
    }

    func discard() {
        guard dictation.state.phase == .recording else { return }
        dictation.onDiscarded()
        _ = microphone.stop()
        activity?.discard()
    }

    /// Asks the user the first time.
    func requestMicrophone() async -> Bool {
        await microphone.requestPermission()
    }

    private func fail(_ error: DictationError) {
        dictation.fail(error)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
