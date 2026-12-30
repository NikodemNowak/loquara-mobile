import Foundation

/// Text dictated for a keyboard, on its way into the field. It is handed out once and only soon after it was
/// spoken, so it never appears where the user does not expect it.
struct PendingText {
    static let maxAge: TimeInterval = 2 * 60

    private struct Offer: Codable {
        let text: String
        let target: TextTarget
        let offeredAt: Date

        func isFresh(at now: Date) -> Bool {
            (0...PendingText.maxAge).contains(now.timeIntervalSince(offeredAt))
        }
    }

    private static let offerKey = "pendingText"
    private static let expectedKey = "pendingTextExpected"
    let defaults: UserDefaults

    /// Where the text of the dictation that runs is wanted; nil if it only makes a note.
    var expected: TextTarget? { read(Self.expectedKey) }

    private var offer: Offer? { read(Self.offerKey) }

    /// A dictation begins, or a keyboard finishes it.
    func expect(_ target: TextTarget?) {
        defaults.removeObject(forKey: Self.offerKey)
        write(target, Self.expectedKey)
    }

    /// The running dictation ended with `text`.
    func offer(_ text: String, now: Date = .now) {
        guard let expected else { return }
        defaults.removeObject(forKey: Self.expectedKey)
        offer(text, to: expected, now: now)
    }

    func offer(_ text: String, to target: TextTarget, now: Date = .now) {
        write(Offer(text: text, target: target, offeredAt: now), Self.offerKey)
    }

    /// Returns the text at most once, and only in the place it was meant for.
    func take(at place: TextTarget, now: Date = .now) -> String? {
        guard let offer, offer.target.matches(place) else { return nil }
        return takeAnywhere(now: now)
    }

    /// For when the user asks for it.
    func takeAnywhere(now: Date = .now) -> String? {
        guard let offer else { return nil }
        defaults.removeObject(forKey: Self.offerKey)
        return offer.isFresh(at: now) ? offer.text : nil
    }

    /// There is text that only the user can place.
    func isWaiting(now: Date = .now) -> Bool {
        offer?.isFresh(at: now) == true
    }

    /// Forgets the text of a deleted note.
    func forget(_ text: String) {
        if offer?.text == text { clear() }
    }

    func clear() {
        defaults.removeObject(forKey: Self.offerKey)
        defaults.removeObject(forKey: Self.expectedKey)
    }

    private func read<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func write<Value: Encodable>(_ value: Value?, _ key: String) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
