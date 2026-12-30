import Foundation
import LoquaraCore

/// Recognition in the Rust core that shows words while they are spoken. It has a thread of its own.
final class RustStream: SpeechStream, @unchecked Sendable {
    private let stream: OpaquePointer

    init(recognizer: OpaquePointer?, languages: [String], vocabulary: [String]) throws {
        stream = try RustSpeechCore.attempt {
            loquara_stream_start(
                recognizer,
                languages.joined(separator: "\n"),
                vocabulary.joined(separator: "\n"),
                $0,
                $1
            )
        }
    }

    deinit { loquara_stream_free(stream) }

    func push(_ samples: [Float]) throws -> StreamUpdate {
        try RustSpeechCore.decode { loquara_stream_push(stream, samples, samples.count, $0, $1) }
    }

    func finish() throws -> Transcript {
        try RustSpeechCore.decode { loquara_stream_finish(stream, $0, $1) }
    }
}
