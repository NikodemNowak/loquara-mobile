import Foundation

@testable import Loquara

let testCatalogue = try! Catalogue(
    json: """
        {
            "languages": [
                {"code": "cs", "tag": "cs", "pack": "pl-cs-sk"},
                {"code": "de", "tag": "de", "pack": "de"},
                {"code": "en", "tag": "en", "pack": "en"},
                {"code": "pl", "tag": "pl", "pack": "pl-cs-sk"},
                {"code": "zh-Hans", "tag": "zh-Hans", "pack": "zh"},
                {"code": "zh-Hant", "tag": "zh-Hant", "pack": "zh"}
            ],
            "packs": [
                {"key": "de", "languages": ["de"], "downloadBytes": 35000000},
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
    /// Called on the recognizing thread.
    var duringRecognition: () -> Void = {}
    /// Called on the recognizing thread during `foreignLanguage`.
    var duringForeignCheck: () -> Void = {}
    var transcript: Transcript? = Transcript()
    var foreignLanguageResult: String?
    private(set) var downloaded: [String] = []
    private(set) var heardLanguages: [String]?
    private(set) var heardVocabulary: [String]?
    private(set) var heardSamples = 0
    private(set) var foreignCheckedSamples = 0
    private(set) var foreignCheckedLanguages: [String]?
    private(set) var unloads = 0
    /// Replaces the stream that is made of `transcribe`.
    var stream: (() throws -> SpeechStream)?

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
        duringRecognition()
        heardLanguages = languages
        heardVocabulary = vocabulary
        heardSamples = samples.count
        guard let transcript else { throw RecognitionFailure(reason: "broken model") }
        return transcript
    }

    func foreignLanguage(_ samples: [Float], languages: [String]) throws -> String? {
        duringForeignCheck()
        foreignCheckedSamples = samples.count
        foreignCheckedLanguages = languages
        return foreignLanguageResult
    }

    func openStream(languages: [String], vocabulary: [String]) throws -> SpeechStream {
        try stream?() ?? SegmentStream(core: self, languages: languages, vocabulary: vocabulary)
    }
}

/// Recognizes one phrase for every tenth of a second or more, and guesses the next one.
final class FakeStream: SpeechStream, @unchecked Sendable {
    private var coming: [String]
    private var said: [String] = []
    private let failsAfter: Int?
    private(set) var heard = 0

    init(phrases: [String], failsAfter: Int? = nil) {
        coming = phrases
        self.failsAfter = failsAfter
    }

    func push(_ samples: [Float]) throws -> StreamUpdate {
        heard += samples.count
        if let failsAfter, heard > failsAfter { throw RecognitionFailure(reason: "broken stream") }
        guard !coming.isEmpty else { return StreamUpdate() }
        said.append(coming.removeFirst())
        return StreamUpdate(phrases: [said.last!], tentative: coming.first ?? "")
    }

    func finish() throws -> Transcript {
        Transcript(text: (said + coming).joined(separator: " "), language: "en")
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
