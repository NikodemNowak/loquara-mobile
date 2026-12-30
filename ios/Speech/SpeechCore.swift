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

/// What a stream made of the samples pushed last.
struct StreamUpdate: Codable, Equatable {
    /// New pieces of text; the ones before never change.
    var phrases: [String] = []
    /// What follows all pieces so far and may still change.
    var tentative = ""
    /// Loudness from 0 to 1.
    var level: Float = 0
    var advice: SoundAdvice?
}

/// Recognizes while somebody speaks. Used from one thread at a time.
protocol SpeechStream: AnyObject, Sendable {
    /// 16 kHz mono samples.
    func push(_ samples: [Float]) throws -> StreamUpdate

    /// The whole text. The stream is over afterwards.
    func finish() throws -> Transcript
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

    /// The same while somebody speaks. Loads the model.
    func openStream(languages: [String], vocabulary: [String]) throws -> SpeechStream
}

extension SpeechCore {
    func openStream(languages: [String], vocabulary: [String]) throws -> SpeechStream {
        SegmentStream(core: self, languages: languages, vocabulary: vocabulary)
    }
}
