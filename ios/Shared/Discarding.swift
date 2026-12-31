import UIKit

/// What becomes of a dictation the user throws away. A long one can be brought back for a moment.
enum Discarding {
    /// Anything shorter was a slip. It leaves without a word.
    static let worthRestoring: TimeInterval = 5
    static let restorable: TimeInterval = 8
    /// Finding the button takes longer by ear.
    static let restorableByEar: TimeInterval = 20

    static func canRestore(recorded: TimeInterval) -> Bool { recorded >= worthRestoring }

    @MainActor
    static var timeToRestore: TimeInterval { UIAccessibility.isVoiceOverRunning ? restorableByEar : restorable }
}
