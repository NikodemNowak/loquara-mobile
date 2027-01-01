import Foundation
import os

/// Notes dictated in the keyboard, waiting for the app to take them. The app's database is private, so
/// each one waits as a file in the App Group.
struct NoteInbox {
    struct Entry: Codable, Equatable {
        let text: String
        /// When the user finished speaking.
        let createdAt: Date
        let duration: TimeInterval
        let language: String
        let trace: [UInt8]
    }

    let folder: URL

    static let group = NoteInbox(folder: AppGroup.container.appending(path: "inbox"))

    /// False if the note could not be written, most likely because the phone is full.
    @discardableResult
    func put(_ entry: Entry) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "\(UUID().uuidString).json")
            try JSONEncoder().encode(entry).write(to: file, options: .atomic)
            return true
        } catch {
            Logger.loquara.error("A note could not be left for the app: \(error)")
            return false
        }
    }

    func deleteAll() {
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files ?? [] { try? FileManager.default.removeItem(at: file) }
    }

    /// Deletes the waiting notes once `save` has kept them. Leaves out what `isDeleted`.
    func empty(except isDeleted: (Entry) -> Bool = { _ in false }, into save: ([Entry]) throws -> Void) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let entries = files.compactMap { try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: $0)) }
        guard !entries.isEmpty else { return }
        do {
            let wanted = entries.filter { !isDeleted($0) }
            if !wanted.isEmpty { try save(wanted) }
            for file in files { try? FileManager.default.removeItem(at: file) }
        } catch {
            Logger.loquara.error("Notes from the keyboard could not be saved: \(String(describing: error))")
        }
    }
}
