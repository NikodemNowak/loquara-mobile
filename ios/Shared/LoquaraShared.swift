import Foundation

/// Shared state across Loquara main app, Keyboard Extension, and WidgetKit.
/// Uses an App Group container plus Darwin notifications for instant updates.
public enum LoquaraShared {
    public static let appGroupId = "group.io.loquara.mobile"
    public static let urlSchemeStart = URL(string: "loquara://record/toggle")!
    public static let urlSchemeKeyboard = URL(string: "loquara://record/toggle?source=keyboard")!
    public static let stateChangedNotification = "io.loquara.mobile.stateChanged" as CFString

    /// Returns `true` when the App Group container is accessible (can be `false`
    /// under free Apple ID / Sideloadly re-signing when entitlements are stripped).
    public static var isAppGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) != nil
    }

    private static let defaults = UserDefaults(suiteName: appGroupId) ?? .standard
    private static let pendingKey = "pendingUtterance"
    private static let pendingControlToggleKey = "pendingControlToggleAt"
    private static let lastTextKey = "lastText"
    private static let recordingKey = "isRecording"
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
        items.removeAll { $0.id == id }
        history = items
    }

    public static func clearHistory() {
        historyLock.lock()
        defer { historyLock.unlock() }
        try? FileManager.default.removeItem(at: historyFileURL())
        defaults.removeObject(forKey: historyKey)
    }

    /// Signals the host app (from ControlWidget) to toggle recording once it becomes active.
    public static func requestPendingControlToggle() {
        defaults.set(Date().timeIntervalSince1970, forKey: pendingControlToggleKey)
    }

    /// Returns `true` at most once if a ControlWidget toggle was requested recently.
    public static func consumePendingControlToggle(maxAge: TimeInterval = 30) -> Bool {
        guard defaults.object(forKey: pendingControlToggleKey) != nil else {
            return false
        }
        let ts = defaults.double(forKey: pendingControlToggleKey)
        defaults.removeObject(forKey: pendingControlToggleKey)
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
    public static func consumePendingUtterance() -> String? {
        guard let data = defaults.data(forKey: pendingKey),
              var packet = try? JSONDecoder().decode(UtterancePacket.self, from: data),
              !packet.consumed else {
            return nil
        }
        packet.consumed = true
        if let updated = try? JSONEncoder().encode(packet) {
            defaults.set(updated, forKey: pendingKey)
        }
        return packet.text
    }

    public static func notifyStateChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(stateChangedNotification),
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
