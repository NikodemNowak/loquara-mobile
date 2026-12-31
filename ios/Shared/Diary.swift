import Foundation
import os

/// What the microphones and the keyboard did lately, for people who report a problem. Never what was said.
///
/// It stays on the phone until the user shares it.
enum Diary {
    private static let maxLines = 300
    private static let maxStored = 60
    private static let queue = DispatchQueue(label: "io.loquara.diary", qos: .utility)
    /// Each process has its own file, as two of them would overwrite each other.
    private static let folder = AppGroup.container.appending(path: "diary", directoryHint: .isDirectory)
    private static let file = folder.appending(path: Bundle.main.bundleIdentifier ?? "tests")
    /// The keyboard's, where the app can read it without the App Group.
    private static let storeKey = "keyboardDiary"
    private static let isKeyboard = Bundle.main.bundleIdentifier?.contains("keyboard") == true

    static func note(_ event: String) {
        Logger.loquara.notice("\(event, privacy: .public)")
        let line =
            Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)) + " "
            + event
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let kept = read(file).suffix(maxLines - 1) + [line]
            try? Data(kept.joined(separator: "\n").utf8).write(to: file, options: .atomic)
            if isKeyboard, !AppGroup.isAvailable {
                SharedState.group.defaults.set(Array(kept.suffix(maxStored)), forKey: storeKey)
            }
        }
    }

    /// Of all processes, in order.
    static func text() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var lines = files.flatMap { file in
            let source = file.lastPathComponent.contains("keyboard") ? "keyboard" : "app"
            return read(file).map { mark($0, source) }
        }
        let stored = (AppGroup.isAvailable ? nil : SharedState.group.defaults.stringArray(forKey: storeKey)) ?? []
        lines += stored.map { mark($0, "keyboard") }
        let link = "shared container \(AppGroup.isAvailable), keyboard seen \(KeyboardAccess.wasSeen)"
        return (["Loquara \(version), iOS \(system)", link] + lines.sorted()).joined(separator: "\n")
    }

    private static func mark(_ line: String, _ source: String) -> String {
        let time = line.prefix { $0 != " " }
        return "\(time) [\(source)]\(line.dropFirst(time.count))"
    }

    private static func read(_ file: URL) -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}
