import Foundation

/// iOS does not tell the app whether its keyboard has full access, so the keyboard leaves word itself.
enum KeyboardAccess {
    private static let key = "keyboardHasFullAccess"

    static var isConfirmed: Bool { SharedState.group.defaults.bool(forKey: key) }

    /// Only a keyboard with full access can write to the App Group.
    static func confirm() {
        if !isConfirmed { SharedState.group.defaults.set(true, forKey: key) }
    }
}
