import Foundation
import LoquaraCore
import os

/// The Rust core (crates/loquara-core), shared with the Android app.
final class RustSpeechCore: SpeechCore, @unchecked Sendable {
    let catalogue: Catalogue
    private let root: String

    /// Never closed: it lives as long as the process and holds no model until one is needed.
    private let recognizer: OpaquePointer?

    /// `savesMemory` keeps models out of the memory iOS counts, for extensions.
    init(root: URL, savesMemory: Bool = false) {
        self.root = root.path(percentEncoded: false)
        recognizer = loquara_open(self.root, 0)
        if savesMemory { loquara_save_memory(recognizer) }
        do {
            catalogue = try Catalogue(json: Self.take(loquara_catalogue_json()) ?? "")
        } catch {
            fatalError("The catalogue is built into the app and must be valid: \(error)")
        }
    }

    func installedPacks() -> Set<String> {
        let keys = Self.take(loquara_installed_packs(root)) ?? ""
        return Set(keys.split(separator: "\n").map(String.init))
    }

    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {
        let progress = ProgressReport(report: progress)
        var reason = [CChar](repeating: 0, count: Self.reasonLength)
        let code = withExtendedLifetime(progress) {
            loquara_pack_download(
                root,
                pack,
                { user, done, total in
                    guard let user else { return true }
                    let progress = Unmanaged<ProgressReport>.fromOpaque(user).takeUnretainedValue()
                    return progress.report(Int64(done), Int64(total))
                },
                Unmanaged.passUnretained(progress).toOpaque(),
                &reason,
                Self.reasonLength
            )
        }
        if code == LOQUARA_OK { return }
        Logger.loquara.error("Download of \(pack) failed: \(String(cString: reason))")
        switch Int(code) {
        case Int(LOQUARA_CANCELLED): throw DownloadFailure.cancelled
        case Int(LOQUARA_NETWORK): throw DownloadFailure.network
        case Int(LOQUARA_STORAGE): throw DownloadFailure.storage
        default: throw DownloadFailure.other
        }
    }

    func remove(_ pack: String) {
        unload()
        var reason = [CChar](repeating: 0, count: Self.reasonLength)
        if loquara_pack_remove(root, pack, &reason, Self.reasonLength) != LOQUARA_OK {
            Logger.loquara.error("Pack \(pack) could not be removed: \(String(cString: reason))")
        }
    }

    func preload(_ languages: [String]) {
        // A failure shows up again, with an explanation, when the recording is transcribed.
        _ = loquara_preload(recognizer, languages.joined(separator: "\n"), nil, 0)
    }

    func unload() {
        loquara_unload(recognizer)
    }

    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        try Self.decode {
            loquara_transcribe(
                recognizer,
                samples,
                samples.count,
                languages.joined(separator: "\n"),
                vocabulary.joined(separator: "\n"),
                $0,
                $1
            )
        }
    }

    func foreignLanguage(_ samples: [Float], languages: [String]) throws -> String? {
        let code = Self.take(
            try Self.attempt {
                loquara_foreign_language(
                    recognizer,
                    samples,
                    samples.count,
                    languages.joined(separator: "\n"),
                    $0,
                    $1
                )
            }
        )
        guard let code, !code.isEmpty else { return nil }
        return code
    }

    func openStream(languages: [String], vocabulary: [String]) throws -> SpeechStream {
        try RustStream(recognizer: recognizer, languages: languages, vocabulary: vocabulary)
    }

    private static let reasonLength = 512

    /// Calls a function that explains in a buffer why it returned nothing.
    static func attempt<Result>(_ call: (UnsafeMutablePointer<CChar>, Int) -> Result?) throws -> Result {
        var reason = [CChar](repeating: 0, count: reasonLength)
        if let result = call(&reason, reasonLength) { return result }
        let failure = RecognitionFailure(reason: String(cString: reason))
        Logger.loquara.error("Recognition failed: \(failure.reason)")
        throw failure
    }

    static func decode<Value: Decodable>(
        _ call: (UnsafeMutablePointer<CChar>, Int) -> UnsafeMutablePointer<CChar>?
    ) throws -> Value {
        let json = take(try attempt(call)) ?? ""
        return try JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }

    private static func take(_ text: UnsafeMutablePointer<CChar>?) -> String? {
        guard let text else { return nil }
        defer { loquara_string_free(text) }
        return String(cString: text)
    }
}

private final class ProgressReport {
    let report: (Int64, Int64) -> Bool

    init(report: @escaping (Int64, Int64) -> Bool) {
        self.report = report
    }
}
