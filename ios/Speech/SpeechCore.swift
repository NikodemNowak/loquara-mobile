import Foundation

struct Transcript: Codable, Equatable {
    var text = ""
    /// Code of the language that was spoken.
    var language = ""
}

enum DownloadFailure: Error {
    case cancelled, network, storage, other
}

struct RecognitionFailure: Error {
    let reason: String
}

/// Speech recognition on this device. Calls block, so keep them off the main thread.
protocol SpeechCore: Sendable {
    var catalogue: Catalogue { get }

    func installedPacks() -> Set<String>

    /// Throws a `DownloadFailure`. `progress` gets the done and total bytes; false cancels the download.
    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws

    func remove(_ pack: String)

    /// Loads what the next `transcribe` with the same languages needs.
    func preload(_ languages: [String])

    /// Frees the model; the next recognition loads it again.
    func unload()

    /// With several `languages` the spoken one is detected.
    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript
}
