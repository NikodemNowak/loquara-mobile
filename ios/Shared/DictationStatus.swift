import Foundation

enum DictationPhase: String, Codable {
    case idle, recording, transcribing
}

enum DictationError: String, Codable {
    /// The user has not allowed the microphone.
    case microphoneDenied
    /// The microphone could not be opened.
    case microphoneFailed
    case noLanguage
    /// The language is still downloading.
    case languageNotReady
    case noSpeech
    /// The recording is too long to be thrown away, and kept in case its language is added.
    case nothingRecognized
    /// There is no room for the note. The recording is kept and tried again later.
    case notSaved
    /// The recording is kept and tried again later.
    case recognitionFailed

    var message: String {
        switch self {
        case .microphoneDenied: localized("error_microphone_denied")
        case .microphoneFailed: localized("error_microphone_failed")
        case .noLanguage: localized("error_no_language")
        case .languageNotReady: localized("languages_preparing")
        case .noSpeech: localized("error_no_speech")
        case .nothingRecognized: localized("error_nothing_recognized")
        case .notSaved: localized("error_not_saved")
        case .recognitionFailed: localized("error_recognition")
        }
    }
}

/// Why a dictation ended by itself. Its text is a note like any other.
enum Ending: Equatable, Sendable {
    case limitReached, diskFull

    var message: String {
        switch self {
        case .limitReached: localized("ending_limit")
        case .diskFull: localized("ending_disk_full")
        }
    }
}

/// What the keyboard shows about the app's dictation.
struct DictationStatus: Codable, Equatable {
    var phase = DictationPhase.idle
    /// Of the running dictation, for `DictationOrders`.
    var id: UUID?
    var error: DictationError?
    var startedAt: Date?
    /// The newest pieces of text recognized so far, in order.
    var phrases: [String] = []
    /// Another app or a call holds the microphone; recording goes on afterwards.
    var isPaused = false
    var advice: SoundAdvice?
    /// The app holds the microphone open, so a dictation can start without opening it.
    var isStandingBy = false
    /// Long enough to be brought back if it is discarded now.
    var isWorthRestoring = false
    /// The dictation `id` was discarded and can be brought back until then.
    var restorableUntil: Date?
}

extension DictationStatus {
    /// What is still true when the app may be gone. iOS suspends an app that waits for the microphone, and
    /// it goes on later.
    func ifAlive(_ isAlive: Bool) -> DictationStatus {
        let needsApp = phase != .idle || isStandingBy || restorableUntil != nil
        return isAlive || isPaused || !needsApp ? self : DictationStatus()
    }

    /// What is left once the user discarded it, even if the app does not know it yet.
    func discarded(until end: Date) -> DictationStatus {
        guard phase == .recording, isWorthRestoring else { return DictationStatus() }
        return DictationStatus(id: id, restorableUntil: end)
    }
}
