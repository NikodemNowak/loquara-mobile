import Foundation

/// What the app and the keyboard tell each other through the App Group.
struct SharedState {
    static let group = SharedState(defaults: UserDefaults(suiteName: AppGroup.id) ?? .standard)

    let defaults: UserDefaults

    var pending: PendingText { PendingText(defaults: defaults) }

    /// Left by the keyboard. Any app can open a loquara:// URL, so the URL alone must not start the
    /// microphone.
    var keyboardRequest: Request { Request(key: "keyboardRequestAt", maxAge: 10, defaults: defaults) }

    /// Left by an App Intent or the keyboard, for the app to start or finish dictating once it is active.
    var toggleRequest: Request { Request(key: "pendingToggleAt", maxAge: 30, defaults: defaults) }

    var status: DictationStatus {
        get { read("dictationStatus") ?? DictationStatus() }
        nonmutating set {
            write(newValue, "dictationStatus")
            DarwinNotification.stateChanged.post()
        }
    }

    /// The user's languages, so that the keyboard can name them without the catalogue.
    var languages: [Language] {
        get { read("languages") ?? [] }
        nonmutating set { write(newValue, "languages") }
    }

    /// The newest note, for pasting.
    var lastNote: String? {
        get { defaults.string(forKey: "lastNote") }
        nonmutating set { defaults.set(newValue, forKey: "lastNote") }
    }

    private func read<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func write(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// A request that counts once and only while it is fresh.
    struct Request {
        let key: String
        let maxAge: TimeInterval
        let defaults: UserDefaults

        func leave(now: Date = .now) {
            defaults.set(now.timeIntervalSince1970, forKey: key)
        }

        func take(now: Date = .now) -> Bool {
            guard let leftAt = defaults.object(forKey: key) as? Double else { return false }
            defaults.removeObject(forKey: key)
            return (0...maxAge).contains(now.timeIntervalSince1970 - leftAt)
        }
    }
}

enum AppURL {
    static let open = URL(string: "loquara://open")!
    static let toggle = URL(string: "loquara://record/toggle?source=keyboard")!
    static let finish = URL(string: "loquara://record/stop")!
}
