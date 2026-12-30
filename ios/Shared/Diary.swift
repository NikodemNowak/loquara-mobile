import Foundation
import os

/// What the microphones and the keyboard did lately, for people who report a problem. Never what was said.
///
/// It stays on the phone until the user shares it.
enum Diary {
    private static let maxLines = 300
    private static let queue = DispatchQueue(label: "io.loquara.diary", qos: .utility)
    /// Each process has its own file, as two of them would overwrite each other.
    private static let folder = AppGroup.container.appending(path: "diary", directoryHint: .isDirectory)
    private static let file = folder.appending(path: Bundle.main.bundleIdentifier ?? "tests")

    static func note(_ event: String) {
        Logger.loquara.notice("\(event, privacy: .public)")
        let line =
            Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)) + " "
            + event
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let kept = read(file).suffix(maxLines - 1) + [line]
            try? Data(kept.joined(separator: "\n").utf8).write(to: file, options: .atomic)
        }
    }

    /// Of all processes, in order.
    static func text() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let lines = files.flatMap { file in
            read(file).map { line in
                let time = line.prefix { $0 != " " }
                let source = file.lastPathComponent.hasSuffix("keyboard") ? "keyboard" : "app"
                return "\(time) [\(source)]\(line.dropFirst(time.count))"
            }
        }
        return (["Loquara \(version), iOS \(system)"] + lines.sorted()).joined(separator: "\n")
    }

    private static func read(_ file: URL) -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}
