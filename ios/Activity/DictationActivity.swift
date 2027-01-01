import ActivityKit
import Foundation

/// The Live Activity shown while dictating and while the app stands by for the next dictation.
struct DictationActivity: ActivityAttributes {
    enum Stage: String, Codable {
        case recording, transcribing, done, failed
        /// Can still be brought back.
        case discarded
    }

    struct ContentState: Codable, Hashable {
        var stage: Stage
        /// The beginning of the note, or what became of it.
        var text = ""
        /// Of the running recording. One activity shows several of them after a standby.
        var startedAt = Date.now
        /// Another app or a call holds the microphone.
        var isPaused = false
        /// Somebody speaks.
        var isHeard = false
        /// The text went to the clipboard by itself.
        var isCopied = false
        /// The microphone stays open until then. `EndStandbyIntent` closes it earlier.
        var standsByUntil: Date?
    }

    /// When the first recording began.
    let startedAt: Date
}

extension DictationActivity.ContentState {
    var title: String {
        if standsByUntil != nil { return localized("standby_ios_active") }
        return switch stage {
        case .recording: localized(isPaused ? "record_ios_waiting" : "record_listening")
        case .transcribing: localized("record_transcribing")
        case .done, .failed, .discarded: text
        }
    }
}
