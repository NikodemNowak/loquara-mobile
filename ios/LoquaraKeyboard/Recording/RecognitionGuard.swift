import Foundation

/// Remembers whether this phone lets the keyboard dictate by itself. Otherwise the app does it.
struct RecognitionGuard {
    /// Measured with the largest packs, with some room to spare.
    static let neededMemory = 30 * 1_048_576
    /// A single failure may have had another reason.
    private static let maxFailures = 2
    /// A call or another app may have held the microphone, so silence does not count forever.
    static let silenceLasts: TimeInterval = 86_400

    private static let key = "keyboardRecognition"
    let defaults: SharedStore
    /// An update of the app or of iOS gives the keyboard another chance.
    var version = [
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
        ProcessInfo.processInfo.operatingSystemVersionString,
    ].joined(separator: " ")
    var availableMemory: () -> Int? = { MemoryUse.available }
    var clock: () -> Date = { .now }

    private struct Record: Codable {
        let version: String
        /// Dictations that never ended, because iOS ended the keyboard first.
        var unfinished = 0
        /// Dictations in which the microphone delivered nothing.
        var silent = 0
        var silentAt: Date?
    }

    var hasEnoughMemory: Bool {
        availableMemory().map { $0 >= Self.neededMemory } ?? true
    }

    var isAllowed: Bool {
        let record = record
        let isSilent =
            record.silent >= Self.maxFailures
            && clock().timeIntervalSince(record.silentAt ?? .distantPast) < Self.silenceLasts
        return record.unfinished < Self.maxFailures && !isSilent && hasEnoughMemory
    }

    func begin() {
        update { $0.unfinished += 1 }
    }

    func end() {
        update { $0.unfinished = 0 }
    }

    func microphoneWorks() {
        if record.silent > 0 { update { $0.silent = 0 } }
    }

    func microphoneIsSilent() {
        update {
            $0.silent += 1
            $0.silentAt = clock()
        }
    }

    private var record: Record {
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        return stored.flatMap { $0.version == version ? $0 : nil } ?? Record(version: version)
    }

    private func update(_ change: (inout Record) -> Void) {
        var record = record
        change(&record)
        defaults.set(try? JSONEncoder().encode(record), forKey: Self.key)
    }
}
