import Foundation
import Observation

/// What the keyboard shows. The app writes some of it; `refresh` reads it again.
@MainActor
@Observable
final class KeyboardModel {
    /// The keyboard's own dictation, or the one that runs in the app.
    var status: DictationStatus { dictation.status == DictationStatus() ? appStatus : dictation.status }
    /// Loudness of the running recording from 0 to 1, about 30 times a second, newest last.
    var levels: [Float] { dictation.levels }
    private var appStatus = DictationStatus()
    private(set) var hasNote = false
    private(set) var languages: [Language] = []
    var hasFullAccess = false
    var needsGlobe = true

    let settings: SettingsStore
    let dictation: KeyboardDictation
    private let shared: SharedState

    init(settings: SettingsStore, dictation: KeyboardDictation, shared: SharedState) {
        self.settings = settings
        self.dictation = dictation
        self.shared = shared
        refresh()
    }

    func refresh() {
        appStatus = shared.status
        hasNote = shared.lastNote != nil
        languages = shared.languages
        settings.reload()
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
        case .idle: return status.error?.message ?? ""
        case .recording: return localized("record_listening")
        case .transcribing: return localized("record_transcribing")
        }
    }

    func switchLanguage() {
        settings.update { $0.withNextLanguage() }
        DarwinNotification.settingsChanged.post()
    }
}
