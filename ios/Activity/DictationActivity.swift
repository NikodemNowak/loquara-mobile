import ActivityKit
import Foundation

/// The Live Activity shown while dictating and while the app stands by for the next dictation.
struct DictationActivity: ActivityAttributes {
    enum Stage: String, Codable {
        case recording, transcribing, done, failed
        /// Can still be brought back.
        case discarded
        /// Foreign language offer lifecycle when dictated from outside the app.
        case foreignAsk, foreignDownloading, foreignOffline, foreignResume, foreignReading, foreignDone, foreignFailed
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
        /// Download fraction in 0...1 during `foreignDownloading`.
        var progress: Double = 0
        /// The second line of the language offer.
        var detail = ""
        /// Code of the offered language, for the compact island.
        var code = ""
        /// The app's language. `text` and `detail` are already in it, the widget takes everything else from it.
        var language = Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// When the first recording began.
    let startedAt: Date
}

extension DictationActivity.ContentState {
    var title: String {
        if standsByUntil != nil { return localized("standby_ios_active", in: language) }
        return switch stage {
        case .recording: localized(isPaused ? "record_waiting" : "record_listening", in: language)
        case .transcribing: localized("record_transcribing", in: language)
        case .done, .failed, .discarded, .foreignAsk, .foreignDownloading, .foreignOffline, .foreignResume,
            .foreignReading, .foreignDone, .foreignFailed:
            text
        }
    }
}
