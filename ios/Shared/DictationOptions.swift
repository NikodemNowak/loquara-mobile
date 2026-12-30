import Foundation

/// Which microphone to record with.
enum MicrophoneChoice: String, Codable, CaseIterable {
    /// The headset, unless the phone hears better.
    case automatic
    case phone
    case headset

    var title: String { localized("microphone_\(rawValue)") }
}

/// How the keyboard writes down what was said.
enum TextStyle: String, Codable, CaseIterable {
    case plain
    /// Like people write to friends: without the last full stop.
    case message
    /// Every sentence on its own line.
    case list

    var title: String { localized("style_\(rawValue)") }
}
