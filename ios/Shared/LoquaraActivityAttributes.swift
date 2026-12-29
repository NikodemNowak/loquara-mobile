import ActivityKit
import Foundation

public struct LoquaraActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var isRecording: Bool
        public var statusText: String
        public var previewText: String

        public init(isRecording: Bool, statusText: String, previewText: String = "") {
            self.isRecording = isRecording
            self.statusText = statusText
            self.previewText = previewText
        }
    }

    public var startedAt: Date
    public init(startedAt: Date = Date()) {
        self.startedAt = startedAt
    }
}
