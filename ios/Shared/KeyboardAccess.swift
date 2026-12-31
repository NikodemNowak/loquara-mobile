import Foundation

/// iOS does not tell the app whether its keyboard has full access, so the keyboard leaves word itself.
/// It cannot do so once access is taken away, which is why this tells only about the past.
enum KeyboardAccess {
    private static let key = "keyboardHasFullAccess"

    static var wasSeen: Bool { SharedState.group.defaults.bool(forKey: key) }

    /// Only a keyboard with full access can write where the app reads.
    static func leaveWord() {
        if !wasSeen { SharedState.group.defaults.set(true, forKey: key) }
    }
}
