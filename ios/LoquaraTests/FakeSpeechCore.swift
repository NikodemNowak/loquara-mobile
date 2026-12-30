import Foundation

@testable import Loquara

let testCatalogue = try! Catalogue(
    json: """
        {
            "languages": [
                {"code": "cs", "tag": "cs", "pack": "pl-cs-sk"},
                {"code": "en", "tag": "en", "pack": "en"},
                {"code": "pl", "tag": "pl", "pack": "pl-cs-sk"},
                {"code": "zh-Hans", "tag": "zh-Hans", "pack": "zh"},
                {"code": "zh-Hant", "tag": "zh-Hant", "pack": "zh"}
            ],
            "packs": [
                {"key": "en", "languages": ["en"], "downloadBytes": 30},
                {"key": "pl-cs-sk", "languages": ["pl", "cs", "sk"], "downloadBytes": 40},
                {"key": "zh", "languages": ["zh-Hans", "zh-Hant"], "downloadBytes": 50}
            ],
            "sharedDownloadBytes": 6
        }
        """
)

final class FakeSpeechCore: SpeechCore, @unchecked Sendable {
    let catalogue = testCatalogue
    var installed: Set<String> = []
    var downloadFailure: DownloadFailure?
    /// Called on the downloading thread.
    var duringDownload: () -> Void = {}
    var transcript: Transcript? = Transcript()
    private(set) var downloaded: [String] = []
    private(set) var heardLanguages: [String]?
    private(set) var heardVocabulary: [String]?
    private(set) var unloads = 0

    func installedPacks() -> Set<String> { installed }

    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {
        _ = progress(50, 100)
        duringDownload()
        if !progress(99, 100) { throw DownloadFailure.cancelled }
        if let downloadFailure { throw downloadFailure }
        downloaded.append(pack)
        installed.insert(pack)
    }

    func remove(_ pack: String) { installed.remove(pack) }

    func preload(_ languages: [String]) {}

    func unload() { unloads += 1 }

    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        heardLanguages = languages
        heardVocabulary = vocabulary
        guard let transcript else { throw RecognitionFailure(reason: "broken model") }
        return transcript
    }
}

/// Files and defaults that no other test sees.
struct Sandbox {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let defaults = UserDefaults(suiteName: UUID().uuidString)!

    var settingsFile: URL { folder.appending(path: "settings.json") }

    init() {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}
