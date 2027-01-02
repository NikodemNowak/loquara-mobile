import XCTest

/// Needs the models, like `RecognitionTests`.
final class MemoryTests: XCTestCase {
    func testRecognitionFitsIntoAKeyboard() throws {
        guard let folder = ProcessInfo.processInfo.environment["LOQUARA_MODELS"] else {
            throw XCTSkip("LOQUARA_MODELS is not set")
        }
        let core = RustSpeechCore(root: URL(filePath: folder), savesMemory: true)
        for pack in core.catalogue.missingPacks(for: ["pl", "en"], installed: core.installedPacks()) {
            try core.download(pack) { _, _ in true }
        }
        // Measure `foreignLanguage` cold on 60 seconds of audio before any ASR model is loaded.
        let minute = try loadWav("de", seconds: 60)
        let beforeCold = MemoryUse.footprint
        let peakCold = PeakMemory()
        let detectedCold = try core.foreignLanguage(minute, languages: ["pl", "en"])
        let highestCold = peakCold.stop()
        let afterCold = MemoryUse.footprint
        core.unload()
        print(
            "Memory for foreignLanguage cold (60s, de): detected \(detectedCold ?? "nil"),",
            "peak \(megabytes(highestCold - beforeCold)),",
            "after \(megabytes(afterCold - beforeCold)),",
            "unloaded \(megabytes(MemoryUse.footprint - beforeCold))"
        )
        XCTAssertEqual(detectedCold, "de")
        XCTAssertLessThan(highestCold - beforeCold, RecognitionGuard.neededMemory)

        let speech = try halfAMinute()
        for languages in [["pl"], ["pl", "en"]] {
            let before = MemoryUse.footprint
            let peak = PeakMemory()
            core.preload(languages)
            let loaded = MemoryUse.footprint
            let transcript = try core.transcribe(speech, languages: languages, vocabulary: [])
            let highest = peak.stop()
            core.unload()
            XCTAssertEqual(transcript.language, "pl")
            print(
                "Memory for \(languages): loaded \(megabytes(loaded - before)), peak \(megabytes(highest - before)),",
                "unloaded \(megabytes(MemoryUse.footprint - before))"
            )
            XCTAssertLessThan(highest - before, RecognitionGuard.neededMemory)
        }

        // Measure `foreignLanguage` warm on 60 seconds of audio after unloading the ASR model.
        let beforeForeign = MemoryUse.footprint
        let peakForeign = PeakMemory()
        let detected = try core.foreignLanguage(minute, languages: ["pl", "en"])
        let highestForeign = peakForeign.stop()
        let afterForeign = MemoryUse.footprint
        core.unload()
        print(
            "Memory for foreignLanguage warm (60s, de): detected \(detected ?? "nil"),",
            "peak \(megabytes(highestForeign - beforeForeign)),",
            "after \(megabytes(afterForeign - beforeForeign)),",
            "unloaded \(megabytes(MemoryUse.footprint - beforeForeign))"
        )
        XCTAssertEqual(detected, "de")
    }

    private func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    private func halfAMinute() throws -> [Float] {
        try loadWav("pl", seconds: 30)
    }

    private func loadWav(_ name: String, seconds: Int) throws -> [Float] {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "wav"))
        let headerSize = 44
        let clip = Data(try Data(contentsOf: file).dropFirst(headerSize)).withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
        return (0..<seconds * Recording.sampleRate).map { clip[$0 % clip.count] }
    }
}

/// Watches the footprint every few milliseconds, as iOS reports only the peak since the start.
private final class PeakMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var highest = 0
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "memory"))

    init() {
        timer.schedule(deadline: .now(), repeating: .milliseconds(3))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = MemoryUse.footprint
            lock.withLock { self.highest = max(self.highest, now) }
        }
        timer.resume()
    }

    func stop() -> Int {
        timer.cancel()
        return lock.withLock { highest }
    }
}
