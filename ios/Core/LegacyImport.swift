import Foundation
import os

/// Moves the data of version 0.2 and older into the present stores. Everything it has read is deleted,
/// so it imports only once.
@MainActor
struct LegacyImport {
    let container: URL
    let defaults: UserDefaults

    private struct HistoryItem: Decodable {
        let text: String
        let durationMs: Int
        let createdAt: Date
    }

    private var historyFile: URL { container.appending(path: "Loquara/history.json") }
    private var modelFolder: URL { container.appending(path: "models") }

    func run(notes: NoteStore, settings: SettingsStore) {
        importHistory(into: notes)
        importVocabulary(into: settings)
        importLanguage(into: settings)
        for key in ["pendingUtterance", "lastText", "isRecording", "isTranscribing"] {
            defaults.removeObject(forKey: key)
        }
    }

    private func importHistory(into notes: NoteStore) {
        // The oldest versions kept the history in the defaults.
        guard let data = (try? Data(contentsOf: historyFile)) ?? defaults.data(forKey: "history") else { return }
        do {
            let items = try JSONDecoder().decode([HistoryItem].self, from: data)
            try notes.add(
                contentsOf: items.reversed().map {
                    Note(text: $0.text, createdAt: $0.createdAt, duration: Double($0.durationMs) / 1000)
                }
            )
        } catch {
            // The old file stays, so nothing is lost.
            Logger.loquara.error("Old notes could not be imported: \(String(describing: error))")
            return
        }
        try? FileManager.default.removeItem(at: historyFile)
        defaults.removeObject(forKey: "history")
    }

    private func importVocabulary(into settings: SettingsStore) {
        guard let terms = defaults.stringArray(forKey: "vocabulary") else { return }
        settings.update { terms.reduce($0) { settings, term in settings.withTerm(term) } }
        defaults.removeObject(forKey: "vocabulary")
    }

    /// Keeps the language only for those who had its model. Onboarding offers it again.
    private func importLanguage(into settings: SettingsStore) {
        if FileManager.default.fileExists(atPath: modelFolder.path(percentEncoded: false)) {
            let language = defaults.string(forKey: "language") ?? "pl"
            settings.update { $0.withLanguage(language) }
            try? FileManager.default.removeItem(at: modelFolder)
        }
        defaults.removeObject(forKey: "language")
    }
}
