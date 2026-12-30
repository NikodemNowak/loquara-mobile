import Foundation

/// What the app and the keyboard tell each other through the App Group.
struct SharedState {
    static let group = SharedState(defaults: UserDefaults(suiteName: AppGroup.id) ?? .standard)

    let defaults: UserDefaults

    var pending: PendingText { PendingText(defaults: defaults) }

    /// Left by the keyboard before it asks the app to start. Any app can open a loquara:// URL or post a
    /// Darwin notification, so these alone must not start the microphone.
    var keyboardRequest: TargetedRequest { targeted("keyboardRequestAt", maxAge: 10) }

    /// Left by the keyboard in which the user taps Done, so that the text appears there and nowhere else.
    var finishRequest: TargetedRequest { targeted("finishRequestAt", maxAge: 10) }

    /// Left by the keyboard before it asks the app to discard, for the same reason.
    var discardRequest: Request { Request(key: "discardRequestAt", maxAge: 5, defaults: defaults) }

    /// The keyboard's request, accepted by the app until it is active.
    var startRequest: TargetedRequest { targeted("pendingStartAt", maxAge: 30) }

    /// Left by an App Intent, for the app to start or finish dictating once it is active.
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

    private func targeted(_ key: String, maxAge: TimeInterval) -> TargetedRequest {
        TargetedRequest(request: Request(key: key, maxAge: maxAge, defaults: defaults))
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

    /// A request of a keyboard, together with the place that waits for the text.
    struct TargetedRequest {
        fileprivate let request: Request

        private var targetKey: String { request.key + ".target" }

        func leave(for target: TextTarget, now: Date = .now) {
            request.defaults.set(try? JSONEncoder().encode(target), forKey: targetKey)
            request.leave(now: now)
        }

        func take(now: Date = .now) -> TextTarget? {
            let target = request.defaults.data(forKey: targetKey)
                .flatMap { try? JSONDecoder().decode(TextTarget.self, from: $0) }
            request.defaults.removeObject(forKey: targetKey)
            return request.take(now: now) ? target ?? TextTarget() : nil
        }
    }
}

enum AppURL {
    static let open = URL(string: "loquara://open")!
    static let start = URL(string: "loquara://record/start")!
    static let finish = URL(string: "loquara://record/stop")!
}
