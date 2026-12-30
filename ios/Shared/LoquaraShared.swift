import Foundation

/// Shared state across Loquara main app, Keyboard Extension, and WidgetKit.
/// Uses an App Group container plus Darwin notifications for instant updates.
public enum LoquaraShared {
    private static let declaredAppGroupId = "group.io.loquara.mobile"

    /// Sideloading tools may register the group under a team-specific name, which
    /// makes the declared one inaccessible. The provisioning profile has the real one.
    public static let appGroupId: String = {
        if isAccessible(declaredAppGroupId) { return declaredAppGroupId }
        return provisionedAppGroups()
            .filter { $0.lowercased().contains("loquara") }
            .sorted()
            .first(where: isAccessible) ?? declaredAppGroupId
    }()

    private static func isAccessible(_ groupId: String) -> Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId) != nil
    }

    private static func provisionedAppGroups() -> [String] {
        // The profile is a signed container with a plain XML plist inside.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    public static let urlSchemeStop = URL(string: "loquara://record/stop")!
    public static let urlSchemeOpen = URL(string: "loquara://open")!
    public static let urlSchemeKeyboard = URL(string: "loquara://record/toggle?source=keyboard")!
    public static let stateChangedNotification = "io.loquara.mobile.stateChanged" as CFString
    /// Posted by the keyboard. The app keeps running in the background while it
    /// records, so it can stop and transcribe without being opened.
    public static let stopRequestedNotification = "io.loquara.mobile.stopRequested" as CFString
    /// In-process: an App Intent left a pending toggle.
    public static let toggleRequested = Notification.Name("io.loquara.mobile.toggleRequested")

    /// Returns `true` when the App Group container is accessible (can be `false`
    /// under free Apple ID / Sideloadly re-signing when entitlements are stripped).
    public static var isAppGroupAvailable: Bool {
        isAccessible(appGroupId)
    }

    private static let defaults = UserDefaults(suiteName: appGroupId) ?? .standard
    private static let pendingKey = "pendingUtterance"
    private static let pendingToggleKey = "pendingToggleAt"
    private static let keyboardRequestKey = "keyboardRequestAt"
    private static let lastTextKey = "lastText"
    private static let recordingKey = "isRecording"
    private static let transcribingKey = "isTranscribing"
    private static let historyKey = "history"
    private static let vocabKey = "vocabulary"
    private static let languageKey = "language"

    public struct UtterancePacket: Codable, Equatable {
        public let id: String
        public let text: String
        public var consumed: Bool
        public let createdAt: Date

        public init(id: String = UUID().uuidString, text: String, consumed: Bool = false, createdAt: Date = Date()) {
            self.id = id
            self.text = text
            self.consumed = consumed
            self.createdAt = createdAt
        }
    }

    public struct HistoryItem: Codable, Identifiable, Equatable {
        public let id: String
        public let text: String
        public let durationMs: Int
        public let decodeMs: Int
        public let createdAt: Date

        public init(id: String = UUID().uuidString, text: String, durationMs: Int, decodeMs: Int, createdAt: Date = Date()) {
            self.id = id
            self.text = text
            self.durationMs = durationMs
            self.decodeMs = decodeMs
            self.createdAt = createdAt
        }

        /// Realtime speed multiplier (e.g. `65` for 65× faster than realtime).
        public var realtimeMultiplier: Int? {
            guard durationMs > 0, decodeMs > 0 else { return nil }
            return max(1, Int((Double(durationMs) / Double(decodeMs)).rounded()))
        }
    }

    public static var isRecording: Bool {
        get { defaults.bool(forKey: recordingKey) }
        set {
            defaults.set(newValue, forKey: recordingKey)
            notifyStateChanged()
        }
    }

    public static var isTranscribing: Bool {
        get { defaults.bool(forKey: transcribingKey) }
        set {
            defaults.set(newValue, forKey: transcribingKey)
            notifyStateChanged()
        }
    }

    public static var lastText: String {
        get { defaults.string(forKey: lastTextKey) ?? "" }
        set { defaults.set(newValue, forKey: lastTextKey) }
    }

    public static var language: String {
        get {
            let code = defaults.string(forKey: languageKey) ?? "pl"
            return ["pl", "cs", "sk"].contains(code) ? code : "pl"
        }
        set {
            let normalized = ["pl", "cs", "sk"].contains(newValue) ? newValue : "pl"
            defaults.set(normalized, forKey: languageKey)
        }
    }

    public static var vocabulary: [String] {
        get { defaults.stringArray(forKey: vocabKey) ?? [] }
        set { defaults.set(newValue, forKey: vocabKey) }
    }

    private static let historyLock = NSLock()

    private static func containerBaseURL() -> URL {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static func historyFileURL() -> URL {
        let dir = containerBaseURL().appendingPathComponent("Loquara", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json", isDirectory: false)
    }

    public static var history: [HistoryItem] {
        get {
            historyLock.lock()
            defer { historyLock.unlock() }
            let url = historyFileURL()
            if let data = try? Data(contentsOf: url),
               let items = try? JSONDecoder().decode([HistoryItem].self, from: data) {
                return items
            }
            // One-time migration from legacy UserDefaults storage
            if let legacyData = defaults.data(forKey: historyKey),
               let items = try? JSONDecoder().decode([HistoryItem].self, from: legacyData) {
                let trimmed = Array(items.prefix(200))
                if let encoded = try? JSONEncoder().encode(trimmed) {
                    try? encoded.write(to: url, options: .atomic)
                }
                defaults.removeObject(forKey: historyKey)
                return trimmed
            }
            return []
        }
        set {
            historyLock.lock()
            defer { historyLock.unlock() }
            let trimmed = Array(newValue.prefix(200))
            let url = historyFileURL()
            if let data = try? JSONEncoder().encode(trimmed) {
                try? data.write(to: url, options: .atomic)
            }
            defaults.removeObject(forKey: historyKey)
        }
    }

    public static func deleteHistoryItem(id: String) {
        var items = history
        if let data = defaults.data(forKey: pendingKey),
           let packet = try? JSONDecoder().decode(UtterancePacket.self, from: data),
           items.contains(where: { $0.id == id && $0.text == packet.text }) {
            defaults.removeObject(forKey: pendingKey)
        }
        items.removeAll { $0.id == id }
        history = items
    }

    public static func clearHistory() {
        historyLock.lock()
        defer { historyLock.unlock() }
        try? FileManager.default.removeItem(at: historyFileURL())
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: historyKey)
    }

    /// Any app can open a `loquara://` URL, so the URL alone must not start the
    /// microphone. The keyboard also leaves this mark in the App Group.
    public static func authorizeKeyboardRequest() {
        defaults.set(Date().timeIntervalSince1970, forKey: keyboardRequestKey)
    }

    public static func consumeKeyboardRequest(maxAge: TimeInterval = 10) -> Bool {
        let ts = defaults.double(forKey: keyboardRequestKey)
        defaults.removeObject(forKey: keyboardRequestKey)
        return (0...maxAge).contains(Date().timeIntervalSince1970 - ts)
    }

    /// Asks the app to toggle recording as soon as it is active.
    public static func requestPendingToggle() {
        defaults.set(Date().timeIntervalSince1970, forKey: pendingToggleKey)
    }

    /// Returns `true` at most once per request, and only if it is recent.
    public static func consumePendingToggle(maxAge: TimeInterval = 30) -> Bool {
        guard defaults.object(forKey: pendingToggleKey) != nil else {
            return false
        }
        let ts = defaults.double(forKey: pendingToggleKey)
        defaults.removeObject(forKey: pendingToggleKey)
        let age = Date().timeIntervalSince1970 - ts
        return age >= 0 && age <= maxAge
    }

    public static func storeCompletedUtterance(text: String, durationMs: Int, decodeMs: Int) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let packet = UtterancePacket(text: clean)
        if let data = try? JSONEncoder().encode(packet) {
            defaults.set(data, forKey: pendingKey)
        }
        lastText = clean
        var items = history
        items.insert(HistoryItem(text: clean, durationMs: durationMs, decodeMs: decodeMs), at: 0)
        history = items
        notifyStateChanged()
    }

    /// Consumes the pending utterance AT MOST ONCE (prevents duplicate paste).
    /// Older transcripts stay available under "Wklej ostatnie" but are never
    /// inserted by themselves into an unrelated text field.
    public static func consumePendingUtterance(maxAge: TimeInterval = 300) -> String? {
        guard let data = defaults.data(forKey: pendingKey),
              var packet = try? JSONDecoder().decode(UtterancePacket.self, from: data),
              !packet.consumed,
              (0...maxAge).contains(Date().timeIntervalSince(packet.createdAt)) else {
            return nil
        }
        packet.consumed = true
        if let updated = try? JSONEncoder().encode(packet) {
            defaults.set(updated, forKey: pendingKey)
        }
        return packet.text
    }

    public static func notifyStateChanged() {
        postDarwin(stateChangedNotification)
    }

    public static func requestStop() {
        postDarwin(stopRequestedNotification)
    }

    private static func postDarwin(_ name: CFString) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name),
            nil, nil, true
        )
    }

    public static func modelDirectory() -> URL {
        let base = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("models/tinyasr-pl", isDirectory: true)
    }
}
