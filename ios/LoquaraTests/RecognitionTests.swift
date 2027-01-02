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

    func testForeignLanguageAndSwitching() throws {
        guard let folder = ProcessInfo.processInfo.environment["LOQUARA_MODELS"] else {
            throw XCTSkip("LOQUARA_MODELS is not set")
        }
        let core = RustSpeechCore(root: URL(filePath: folder))
        for pack in core.catalogue.missingPacks(for: ["pl", "en"], installed: core.installedPacks()) {
            try core.download(pack) { _, _ in true }
        }

        // Foreign language detection on real German audio with only PL/EN chosen.
        let german = try samples("de")
        XCTAssertEqual(try core.foreignLanguage(german, languages: ["pl", "en"]), "de")
        XCTAssertNil(try core.foreignLanguage(german, languages: ["pl", "de"]))
        XCTAssertNil(try core.foreignLanguage(try samples("pl"), languages: ["pl", "en"]))

        // Live language switching PL -> EN -> PL with `continues` parts joined by one space.
        let polish = try samples("pl")
        let english = try samples("en")
        let pause = [Float](repeating: 0, count: Recording.sampleRate)
        let audio = polish + pause + english + pause + polish
        let stream = try core.openStream(languages: ["pl", "en"], vocabulary: [])
        let piece = Recording.sampleRate / 10
        var parts: [TextPart] = []
        for start in stride(from: 0, to: audio.count, by: piece) {
            let end = min(start + piece, audio.count)
            var update = try stream.push(Array(audio[start..<end]))
            parts.append(contentsOf: update.parts)
            while update.waiting > 2 {
                Thread.sleep(forTimeInterval: 0.01)
                update = try stream.push([])
                parts.append(contentsOf: update.parts)
            }
        }
        for _ in 0..<20 {
            let update = try stream.push([])
            parts.append(contentsOf: update.parts)
            if update.waiting == 0 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let result = try stream.finish()
        print("Switched: parts=\(parts.map { ($0.language, $0.continues) }) result=\(result)")
        XCTAssertFalse(result.text.contains("\n\n"), result.text)
        XCTAssertTrue(result.text.contains("biura podróży"), result.text)
        XCTAssertTrue(result.text.contains("satellite"), result.text)
        XCTAssertEqual(result.language, "pl")
        XCTAssertTrue(parts.allSatisfy(\.continues))
        core.unload()
    }
}
