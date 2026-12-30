import Foundation
import Observation
import os

/// A small file in the App Group, because the keyboard switches the language too.
@MainActor
@Observable
final class SettingsStore {
    nonisolated static let groupFile = AppGroup.container.appending(path: "settings.json")

    private(set) var value: Settings
    @ObservationIgnored var onChange: (Settings) -> Void = { _ in }
    private let file: URL

    init(file: URL = SettingsStore.groupFile) {
        self.file = file
        value = Self.read(file) ?? Settings()
    }

    func update(_ change: (Settings) -> Settings) {
        // The other process may have written the file since it was read here.
        reload()
        let next = change(value)
        guard next != value else { return }
        set(next)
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
        if let stored = Self.read(file), stored != value { set(stored) }
    }

    private func set(_ settings: Settings) {
        value = settings
        onChange(settings)
    }

    private static func read(_ file: URL) -> Settings? {
        try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))
    }
}

extension Logger {
    static let loquara = Logger(subsystem: "io.loquara.mobile", category: "Loquara")
}
