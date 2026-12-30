import Foundation

/// What the user could do to be understood better, while they speak.
enum SoundAdvice: String, Codable {
    /// The microphone delivers nothing at all, e.g. another device holds it.
    case silent
    case tooQuiet
    case tooNoisy
    case tooLoud

    var message: String {
        switch self {
        case .silent: localized("advice_silent")
        case .tooQuiet: localized("advice_too_quiet")
        case .tooNoisy: localized("advice_too_noisy")
        case .tooLoud: localized("advice_too_loud")
        }
    }
}
