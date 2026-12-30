import Foundation
import Observation

/// What the keyboard shows. The app writes some of it; `refresh` reads it again.
@MainActor
@Observable
final class KeyboardModel {
    /// As many as any wave can show.
    private static let maxLevels = 300

    /// The keyboard's own dictation, or the one that runs in the app.
    var status: DictationStatus { dictation.status == DictationStatus() ? appStatus : dictation.status }
    /// Loudness of the running recording from 0 to 1, about 30 times a second, newest last.
    var levels: [Float] { dictation.status.phase == .recording ? dictation.levels : appLevels }
    private(set) var appStatus = DictationStatus()
    private var appLevels: [Float] = []
    private(set) var hasNote = false
    /// Dictated text that does not belong to this field, so only the user can insert it.
    private(set) var hasPendingText = false
    private(set) var languages: [Language] = []
    var hasFullAccess = false
    var needsGlobe = true

    let settings: SettingsStore
    let dictation: KeyboardDictation
    private let shared: SharedState
    private let signal: LiveSignal
    private var seenLevels: UInt32 = 0
    private var watching: Task<Void, Never>?

    init(settings: SettingsStore, dictation: KeyboardDictation, shared: SharedState, signal: LiveSignal) {
        self.settings = settings
        self.dictation = dictation
        self.shared = shared
        self.signal = signal
        refresh()
    }

    func refresh() {
        readStatus()
        hasNote = shared.lastNote != nil
        hasPendingText = shared.pending.isWaiting()
        languages = shared.languages
        settings.reload()
    }

    /// Follows a dictation in the app while the keyboard is on the screen.
    func watch() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                follow()
                let isRecording = appStatus.phase == .recording
                try? await Task.sleep(for: isRecording ? .milliseconds(33) : .milliseconds(500))
            }
        }
    }

    func stopWatching() {
        watching?.cancel()
        watching = nil
    }

    private func follow() {
        // Also notices when the app is gone, which it cannot announce.
        if appStatus != DictationStatus() || signal.isAlive { readStatus() }
        guard appStatus.phase == .recording else { return }
        let new = signal.levels(after: seenLevels)
        seenLevels = signal.levelCount
        if !new.isEmpty { appLevels = (appLevels + new).suffix(Self.maxLevels) }
    }

    private func readStatus() {
        let status = shared.status.ifAlive(signal.isAlive)
        guard status != appStatus else { return }
        if status.phase == .recording, appStatus.phase != .recording {
            appLevels = []
            seenLevels = signal.levelCount
        }
        appStatus = status
    }

    /// Nil while there is nothing to switch between.
    var languageName: String? {
        guard settings.value.languages.count > 1 else { return nil }
        guard let code = settings.value.language else { return localized("languages_auto_short") }
        return languages.first { $0.code == code }?.shortName ?? code.uppercased()
    }

    /// The same for VoiceOver.
    var languageDescription: String {
        languages.first { $0.code == settings.value.language }?.displayName() ?? localized("languages_auto")
    }

    var message: String {
        if !hasFullAccess { return localized("keyboard_ios_full_access") }
        switch status.phase {
        case .idle: return status.error?.message ?? (status.isStandingBy ? localized("standby_active") : "")
        case .recording:
            if status.isPaused { return localized("record_paused") }
            return status.advice?.message ?? localized("record_listening")
        case .transcribing: return localized("record_transcribing")
        }
    }

    func switchLanguage() {
        settings.update { $0.withNextLanguage() }
        DarwinNotification.settingsChanged.post()
        dictation.followLanguages()
    }
}
