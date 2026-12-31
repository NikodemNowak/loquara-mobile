import Foundation
import Observation
import os

/// A small file in the App Group, or a value in the `KeychainStore`, because the keyboard switches the language too.
@MainActor
@Observable
final class SettingsStore {
    nonisolated static let groupFile = AppGroup.container.appending(path: "settings.json")

    private(set) var value: Settings
    @ObservationIgnored var onChange: (Settings) -> Void = { _ in }
    private let file: URL
    /// Takes the place of the file if the processes share none.
    private let store: SharedStore?
    private nonisolated static let storeKey = "settings"
    private nonisolated static var groupStore: SharedStore? { AppGroup.isAvailable ? nil : SharedState.group.defaults }

    /// What the widget needs, which only looks.
    nonisolated static var saved: Settings { read(groupStore) ?? read(groupFile) ?? Settings() }

    /// The settings of the app and the keyboard.
    convenience init() {
        self.init(file: Self.groupFile, store: Self.groupStore)
    }

    init(file: URL, store: SharedStore? = nil) {
        self.file = file
        self.store = store
        let kept = Self.read(file)
        value = Self.read(store) ?? kept ?? Settings()
        // From a version that had only the file.
        if let store, kept != nil, Self.read(store) == nil { Self.write(value, to: store) }
    }

    func update(_ change: (Settings) -> Settings) {
        // The other process may have written the file since it was read here.
        reload()
        let next = change(value)
        guard next != value else { return }
        set(next)
        if let store { Self.write(next, to: store) }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
        } catch {
            // Still applies until the app restarts.
            Logger.loquara.error("Settings could not be saved: \(error)")
        }
    }

    func reload() {
        if let stored = Self.read(store) ?? Self.read(file), stored != value { set(stored) }
    }

    private func set(_ settings: Settings) {
        value = settings
        onChange(settings)
    }

    private nonisolated static func read(_ store: SharedStore?) -> Settings? {
        store?.data(forKey: storeKey).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    private static func write(_ settings: Settings, to store: SharedStore) {
        store.set(try? JSONEncoder().encode(settings), forKey: storeKey)
    }

    private nonisolated static func read(_ file: URL) -> Settings? {
        try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))
    }
}

extension Logger {
    static let loquara = Logger(subsystem: "io.loquara.mobile", category: "Loquara")
}
