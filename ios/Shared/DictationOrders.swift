import Foundation

/// What the user decided in the keyboard about a dictation that runs in the app. iOS may have suspended the
/// app, so a decision waits until it is carried out, and it only ever concerns that one dictation.
struct DictationOrders {
    private struct Order: Codable {
        /// Where the text is wanted; nil to throw the dictation away.
        let target: TextTarget?
        let givenAt: Date
    }

    private static let prefix = "dictationOrder."
    /// For orders about dictations of which nothing is left.
    private static let maxAge: TimeInterval = 24 * 60 * 60

    let defaults: SharedStore

    func discard(_ id: UUID, now: Date = .now) {
        give(Order(target: nil, givenAt: now), to: id)
    }

    func finish(_ id: UUID, for target: TextTarget, now: Date = .now) {
        if !isDiscarded(id) { give(Order(target: target, givenAt: now), to: id) }
    }

    /// The user wants a discarded dictation after all, and its text here.
    func restore(_ id: UUID, for target: TextTarget, now: Date = .now) {
        give(Order(target: target, givenAt: now), to: id)
    }

    func isDiscarded(_ id: UUID) -> Bool { discardedAt(id) != nil }

    func discardedAt(_ id: UUID) -> Date? {
        order(for: id).flatMap { $0.target == nil ? $0.givenAt : nil }
    }

    /// Long after the tap it matches no place, so the text waits until the user asks for it.
    func finishTarget(_ id: UUID, now: Date = .now) -> TextTarget? {
        guard let order = order(for: id), let target = order.target else { return nil }
        return (0...PendingText.maxAge).contains(now.timeIntervalSince(order.givenAt)) ? target : TextTarget()
    }

    /// Nothing is left of the dictation.
    func forget(_ id: UUID) {
        defaults.removeObject(forKey: Self.prefix + id.uuidString)
    }

    func forgetOld(except ids: Set<UUID>, now: Date = .now) {
        for key in defaults.keys where key.hasPrefix(Self.prefix) {
            guard let id = UUID(uuidString: String(key.dropFirst(Self.prefix.count))) else { continue }
            let isOld = order(for: id).map { now.timeIntervalSince($0.givenAt) > Self.maxAge } ?? true
            if isOld, !ids.contains(id) { forget(id) }
        }
    }

    private func give(_ order: Order, to id: UUID) {
        defaults.set(try? JSONEncoder().encode(order), forKey: Self.prefix + id.uuidString)
    }

    private func order(for id: UUID) -> Order? {
        defaults.data(forKey: Self.prefix + id.uuidString).flatMap { try? JSONDecoder().decode(Order.self, from: $0) }
    }
}
