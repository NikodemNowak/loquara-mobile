import Foundation

/// The last dictated text, waiting for the keyboard. It is handed out once, and only shortly after it
/// was spoken, so old text never appears in a field opened much later.
struct PendingText {
    static let maxAge: TimeInterval = 2 * 60

    private struct Offer: Codable {
        let noteID: Int64
        let text: String
        let offeredAt: Date
    }

    private static let key = "pendingText"
    let defaults: UserDefaults

    private var offer: Offer? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Offer.self, from: $0) }
    }

    func offer(_ text: String, noteID: Int64, now: Date = .now) {
        let offer = Offer(noteID: noteID, text: text, offeredAt: now)
        defaults.set(try? JSONEncoder().encode(offer), forKey: Self.key)
    }

    /// Returns the text at most once.
    func take(now: Date = .now) -> String? {
        guard let offer else { return nil }
        defaults.removeObject(forKey: Self.key)
        return (0...Self.maxAge).contains(now.timeIntervalSince(offer.offeredAt)) ? offer.text : nil
    }

    /// Forgets the text of a deleted note.
    func forget(noteID: Int64) {
        if offer?.noteID == noteID { forget() }
    }

    func forget() {
        defaults.removeObject(forKey: Self.key)
    }
}
