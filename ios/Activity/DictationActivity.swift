import ActivityKit
import Foundation

/// The Live Activity shown while dictating.
struct DictationActivity: ActivityAttributes {
    enum Stage: String, Codable {
        case recording, transcribing, done, failed
    }

    struct ContentState: Codable, Hashable {
        var stage: Stage
        /// The beginning of the note, or why there is none.
        var text = ""
    }

    let startedAt: Date
}

extension DictationActivity.ContentState {
    var title: String {
        switch stage {
        case .recording: localized("record_listening")
        case .transcribing: localized("record_transcribing")
        case .done, .failed: text
        }
    }
}
