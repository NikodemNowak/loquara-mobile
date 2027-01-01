import UIKit
import UniformTypeIdentifiers

extension UIPasteboard {
    /// For text that nobody asked to copy. It stays on this phone and does not go to the user's other devices.
    func copyByItself(_ text: String) {
        setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    }
}
