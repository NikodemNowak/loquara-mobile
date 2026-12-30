import Foundation

/// Text dictated with the keyboard, on its way into the field. It is handed out once and only soon after
/// it was spoken, so it never appears where the user does not expect it.
struct PendingText {
    static let maxAge: TimeInterval = 2 * 60

    private struct Offer: Codable {
        let noteID: Int64
        let text: String
        let offeredAt: Date
    }

    private static let offerKey = "pendingText"
    private static let expectedKey = "pendingTextExpected"
    let defaults: UserDefaults

    private var offer: Offer? {
        defaults.data(forKey: Self.offerKey).flatMap { try? JSONDecoder().decode(Offer.self, from: $0) }
    }

    /// A dictation begins. Unless the keyboard asked for it, it only makes a note.
    func expect(forKeyboard: Bool) {
        clear()
        defaults.set(forKeyboard, forKey: Self.expectedKey)
    }

    func offer(_ text: String, noteID: Int64, now: Date = .now) {
        guard defaults.bool(forKey: Self.expectedKey) else { return }
        let offer = Offer(noteID: noteID, text: text, offeredAt: now)
        defaults.set(try? JSONEncoder().encode(offer), forKey: Self.offerKey)
    }

    /// Returns the text at most once.
    func take(now: Date = .now) -> String? {
        guard let offer else { return nil }
        clear()
        return (0...Self.maxAge).contains(now.timeIntervalSince(offer.offeredAt)) ? offer.text : nil
    }

    /// Forgets the text of a deleted note.
    func forget(noteID: Int64) {
        if offer?.noteID == noteID { clear() }
    }

    func clear() {
        defaults.removeObject(forKey: Self.offerKey)
        defaults.removeObject(forKey: Self.expectedKey)
    }
}
