import XCTest

@testable import Loquara

/// Real recognition. It downloads about 80 MB, so it runs only with a folder for the models:
///
///     TEST_RUNNER_LOQUARA_MODELS=<dir> xcodebuild test …
final class RecognitionTests: XCTestCase {
    private func samples(_ name: String) throws -> [Float] {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "wav"))
        let headerSize = 44
        let data = Data(try Data(contentsOf: file).dropFirst(headerSize))
        return data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
    }

    func testDownloadsDetectsAndRecognizes() throws {
        guard let folder = ProcessInfo.processInfo.environment["LOQUARA_MODELS"] else {
            throw XCTSkip("LOQUARA_MODELS is not set")
        }
        let core = RustSpeechCore(root: URL(filePath: folder))
        XCTAssertGreaterThan(core.catalogue.languages.count, 30)
        XCTAssertThrowsError(try core.download("pl-cs-sk") { _, _ in false }) {
            XCTAssertEqual($0 as? DownloadFailure, .cancelled)
        }
        for pack in core.catalogue.missingPacks(for: ["pl", "en"], installed: core.installedPacks()) {
            var last: Int64 = 0
            try core.download(pack) { done, total in
                last = done
                return done <= total
            }
            XCTAssertGreaterThan(last, 0)
        }
        core.preload(["pl", "en"])

        let polish = try core.transcribe(try samples("pl"), languages: ["pl", "en"], vocabulary: ["biuro podróży"])
        XCTAssertEqual(polish.language, "pl")
        XCTAssertTrue(polish.text.contains("podróży"), polish.text)
        let english = try core.transcribe(try samples("en"), languages: ["pl", "en"], vocabulary: [])
        XCTAssertEqual(english.language, "en")
        XCTAssertTrue(english.text.contains("satellite"), english.text)
        print("Recognized: \(polish) \(english)")

        let stream = try core.openStream(languages: ["pl", "en"], vocabulary: [])
        let speech = try samples("pl") + [Float](repeating: 0, count: 10 * Recording.sampleRate)
        let piece = Recording.sampleRate / 10
        var textBeforeTheEnd = ""
        for start in stride(from: 0, to: speech.count - piece, by: piece) where textBeforeTheEnd.isEmpty {
            let update = try stream.push(Array(speech[start..<start + piece]))
            textBeforeTheEnd = (update.phrases + [update.tentative]).joined()
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertFalse(textBeforeTheEnd.isEmpty, "words appear while somebody speaks")

        let silence = [Float](repeating: 0, count: Recording.sampleRate)
        XCTAssertEqual(try core.transcribe(silence, languages: ["pl"], vocabulary: []), Transcript())
        core.unload()
        XCTAssertThrowsError(try core.transcribe(try samples("pl"), languages: ["ja"], vocabulary: []))
    }
}
