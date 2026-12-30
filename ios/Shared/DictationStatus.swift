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
    case recognitionFailed

    var message: String {
        switch self {
        case .microphoneDenied: localized("error_microphone_denied")
        case .microphoneFailed: localized("error_microphone_failed")
        case .noLanguage: localized("error_no_language")
        case .languageNotReady: localized("languages_preparing")
        case .noSpeech: localized("error_no_speech")
        case .recognitionFailed: localized("error_recognition")
        }
    }
}

/// What the keyboard shows about the app's dictation.
struct DictationStatus: Codable, Equatable {
    var phase = DictationPhase.idle
    var error: DictationError?
}
