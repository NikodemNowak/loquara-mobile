import Foundation

/// What the app and the keyboard tell each other.
struct SharedState {
    /// Both stores may be used from any thread.
    nonisolated(unsafe) static let group = SharedState(defaults: AppGroup.isAvailable ? groupDefaults : KeychainStore())
    private static var groupDefaults: UserDefaults { UserDefaults(suiteName: AppGroup.id) ?? .standard }

    let defaults: SharedStore

    var pending: PendingText { PendingText(defaults: defaults) }

    var orders: DictationOrders { DictationOrders(defaults: defaults) }

    /// Left by the keyboard before it asks the app to start. Any app can open a loquara:// URL or post a
    /// Darwin notification, so these alone must not start the microphone.
    var keyboardRequest: StartRequest { StartRequest(key: "keyboardRequestAt", maxAge: 10, defaults: defaults) }

    /// The keyboard's request, accepted by the app until it is active.
    var startRequest: StartRequest { StartRequest(key: "pendingStartAt", maxAge: 30, defaults: defaults) }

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

    /// Code of the language spoken last.
    var lastLanguage: String? {
        get { defaults.string(forKey: "lastLanguage") }
        nonmutating set { defaults.set(newValue, forKey: "lastLanguage") }
    }

    /// Words of the first language appear sooner while the spoken one is not certain yet.
    func likeliestFirst(_ languages: [String]) -> [String] {
        languages.filter { $0 == lastLanguage } + languages.filter { $0 != lastLanguage }
    }

    /// The newest note, for pasting.
    var lastNote: String? {
        get { defaults.string(forKey: "lastNote") }
        nonmutating set { defaults.set(newValue, forKey: "lastNote") }
    }

    /// Written by the app, which iOS tells about changes at once.
    var isMicrophoneAllowed: Bool {
        get { defaults.bool(forKey: "isMicrophoneAllowed") }
        nonmutating set { defaults.set(newValue, forKey: "isMicrophoneAllowed") }
    }

    /// A foreign-language offer meant for the keyboard strip, never duplicated in the app.
    var foreignOffer: ForeignOffer? {
        get { read("foreignOffer") }
        nonmutating set {
            write(newValue, "foreignOffer")
            DarwinNotification.stateChanged.post()
        }
    }

    /// An accepted offer until it ends, so that the app can take it up again.
    var foreignJob: ForeignOffer? {
        get { read("foreignJob") }
        nonmutating set { write(newValue, "foreignJob") }
    }

    /// The user's answer to a foreign-language offer shown in the keyboard.
    var foreignAnswer: ForeignAnswer? {
        get { read("foreignAnswer") }
        nonmutating set {
            write(newValue, "foreignAnswer")
            DarwinNotification.ordered.post()
        }
    }

    /// What the keyboard last inserted, which it may replace with a corrected text.
    var lastInsertion: Insertion? {
        get { read("lastInsertion") }
        nonmutating set { write(newValue, "lastInsertion") }
    }

    /// When the user last deleted all notes. The keyboard may have been transcribing at that moment.
    var notesDeletedAt: Date? {
        get { defaults.object(forKey: "notesDeletedAt") as? Date }
        nonmutating set { defaults.set(newValue, forKey: "notesDeletedAt") }
    }

    /// Whether the user deleted what was said. Speech that went on afterwards is still wanted.
    func isDeleted(spokenUntil end: Date) -> Bool {
        notesDeletedAt.map { end <= $0 } ?? false
    }

    struct Insertion: Codable, Equatable {
        let text: String
        let document: UUID?

        /// Whether `text` still stands right before the cursor of this field, so that it may be replaced.
        func canBeReplaced(before: String?, selected: String?, in field: UUID?) -> Bool {
            guard let document, document == field, selected?.isEmpty ?? true, !text.isEmpty else { return false }
            return before?.hasSuffix(text) ?? false
        }
    }

    private func read<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func write(_ value: (some Encodable)?, _ key: String) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    /// A request that counts once and only while it is fresh.
    struct Request {
        let key: String
        let maxAge: TimeInterval
        let defaults: SharedStore

        func leave(now: Date = .now) {
            defaults.set(now.timeIntervalSince1970, forKey: key)
        }

        func take(now: Date = .now) -> Bool {
            guard let leftAt = defaults.object(forKey: key) as? Double else { return false }
            defaults.removeObject(forKey: key)
            return (0...maxAge).contains(now.timeIntervalSince1970 - leftAt)
        }
    }

    /// What the keyboard asks the app to begin.
    struct Start: Codable, Equatable {
        /// The keyboard chooses it, to be able to take the dictation back before the app answers.
        let id: UUID
        let target: TextTarget
        /// Tells the app whether it was on the screen at that moment.
        var askedAt = Date.now
    }

    struct StartRequest {
        private let request: Request

        fileprivate init(key: String, maxAge: TimeInterval, defaults: SharedStore) {
            request = Request(key: key, maxAge: maxAge, defaults: defaults)
        }

        private var contentKey: String { request.key + ".content" }

        func leave(_ start: Start, now: Date = .now) {
            request.defaults.set(try? JSONEncoder().encode(start), forKey: contentKey)
            request.leave(now: now)
        }

        func take(now: Date = .now) -> Start? {
            let start = request.defaults.data(forKey: contentKey)
                .flatMap { try? JSONDecoder().decode(Start.self, from: $0) }
            request.defaults.removeObject(forKey: contentKey)
            return request.take(now: now) ? start : nil
        }
    }
}

enum AppURL {
    static let open = URL(string: "loquara://open")!
    static let start = URL(string: "loquara://record/start")!
    static let finish = URL(string: "loquara://record/stop")!
    static let foreignAdd = URL(string: "loquara://foreign/add")!
}
