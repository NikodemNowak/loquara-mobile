import Foundation

/// Recognizes piece by piece with `transcribe`, cutting where the speaker is quietest.
final class SegmentStream: SpeechStream, @unchecked Sendable {
    private static let segment = Recording.sampleRate * 20
    /// A cut is looked for only here, so that pieces do not get too short.
    private static let earliestCut = Recording.sampleRate * 10
    private static let window = Recording.sampleRate / 5

    private let core: SpeechCore
    private var languages: [String]
    private let vocabulary: [String]
    private var samples: [Float] = []
    private var transcript = Transcript()

    init(core: SpeechCore, languages: [String], vocabulary: [String]) {
        self.core = core
        self.languages = languages
        self.vocabulary = vocabulary
        core.preload(languages)
    }

    func push(_ new: [Float]) throws -> StreamUpdate {
        samples += new
        var update = StreamUpdate()
        while samples.count >= Self.segment {
            let cut = Self.quietestSpot(in: samples)
            let text = try recognize(Array(samples[..<cut]))
            samples.removeFirst(cut)
            if !text.isEmpty { update.phrases.append(text) }
        }
        return update
    }

    func finish() throws -> Transcript {
        if !samples.isEmpty { _ = try recognize(samples) }
        samples = []
        return transcript
    }

    private func recognize(_ piece: [Float]) throws -> String {
        let result = try core.transcribe(piece, languages: languages, vocabulary: vocabulary)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        // Nobody changes the language within a dictation, while short pieces are easily mistaken.
        if transcript.language.isEmpty, !result.language.isEmpty {
            transcript.language = result.language
            languages = [result.language]
        }
        transcript.text += transcript.text.isEmpty ? text : " " + text
        return text
    }

    private static func quietestSpot(in samples: [Float]) -> Int {
        let starts = stride(from: earliestCut, to: segment - window, by: window / 2)
        let quietest = starts.min { energy(samples[$0..<$0 + window]) < energy(samples[$1..<$1 + window]) }
        return (quietest ?? segment - window) + window / 2
    }

    private static func energy(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { $0 + $1 * $1 }
    }
}
