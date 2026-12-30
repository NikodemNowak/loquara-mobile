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
    }

    private func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    private func halfAMinute() throws -> [Float] {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pl", withExtension: "wav"))
        let headerSize = 44
        let clip = Data(try Data(contentsOf: file).dropFirst(headerSize)).withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
        return (0..<30 * SampleBuffer.sampleRate).map { clip[$0 % clip.count] }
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
