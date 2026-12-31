import XCTest

@testable import Loquara

/// Hours of real speech on the whole way from the microphone to the note, as fast as the recognition follows.
/// Each test is a process of its own:
///
///     TEST_RUNNER_LOQUARA_HOURS=<folder> TEST_RUNNER_LOQUARA_MINUTES=120 xcodebuild test …
@MainActor
final class LongRecordingTests: XCTestCase {
    private struct Stuck: Error {}

    private struct Setup {
        let folder: URL
        let minutes: Int
        let core: CountingCore
        let notes: NoteStore
        let dictation: Dictation
        let recordings: RecordingFolder
    }

    func testHoursBecomeANote() async throws {
        let setup = try await setUpAll()
        try await feed(setup, minutes: setup.minutes)
        let start = ContinuousClock.now
        await setup.dictation.finish()
        print("LONG: finished in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        let note = try XCTUnwrap(setup.notes.notes.first)
        XCTAssertEqual(note.duration, Double(setup.minutes) * 60, accuracy: 1)
        report(note)
        let words = note.text.split { $0.isWhitespace }.count
        XCTAssertGreaterThan(words, setup.minutes * 60)
        XCTAssertEqual(setup.notes.notes.matching("podróży").count, 1)
        XCTAssertEqual(setup.recordings.ids, [])
    }

    /// Ends the process, as an empty battery would.
    func testCutOffInTheMiddle() async throws {
        let setup = try await setUpAll()
        try await feed(setup, minutes: setup.minutes / 2)
        print("LONG: cut off after \(setup.minutes / 2) minutes")
        fflush(stdout)
        kill(getpid(), SIGKILL)
    }

    func testCutOffRecordingBecomesANote() async throws {
        let setup = try await setUpAll()
        XCTAssertEqual(setup.recordings.ids.count, 1)
        try await Task.sleep(for: .seconds(RecordingFolder.quietTime + 1))
        let start = ContinuousClock.now
        await setup.dictation.recover(from: [setup.recordings])
        let heard = setup.core.heard / Recording.sampleRate
        print("LONG: rescued in \((ContinuousClock.now - start) / .milliseconds(1)) ms, heard again \(heard) s")
        let note = try XCTUnwrap(setup.notes.notes.first)
        XCTAssertEqual(note.duration, Double(setup.minutes / 2) * 60, accuracy: 1)
        report(note)
        XCTAssertLessThan(heard, 11 * 60, "most of it was recognized before")
        XCTAssertTrue(setup.dictation.state.hasRescued)
        XCTAssertEqual(setup.recordings.ids, [])
    }

    private func setUpAll() async throws -> Setup {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LOQUARA_HOURS"] else { throw XCTSkip("LOQUARA_HOURS is not set") }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let core = CountingCore(root: folder.appending(path: "models"))
        let settings = SettingsStore(file: folder.appending(path: "settings.json"))
        let packs = LanguagePacks(core: core, settings: settings)
        await packs.add(["pl", "en"]).value
        print("LONG: languages \(core.installedPacks().sorted())")
        let notes = try NoteStore(path: ":memory:")
        let recordings = RecordingFolder(url: folder.appending(path: "recordings"))
        let dictation = Dictation(
            core: core,
            packs: packs,
            settings: settings,
            notes: notes,
            shared: SharedState(defaults: UserDefaults(suiteName: UUID().uuidString)!),
            signal: LiveSignal(file: folder.appending(path: "signal")),
            recordings: recordings,
            copy: { _ in }
        )
        let minutes = environment["LOQUARA_MINUTES"].flatMap(Int.init) ?? 120
        return Setup(
            folder: folder,
            minutes: minutes,
            core: core,
            notes: notes,
            dictation: dictation,
            recordings: recordings
        )
    }

    /// The recordings again and again, with a pause after each.
    private func feed(_ setup: Setup, minutes: Int) async throws {
        let speech = samples("pl") + [Float](repeating: 0.0001, count: 3 * Recording.sampleRate / 2)
        let sink = setup.dictation.open(["pl", "en"])
        setup.dictation.onRecordingStarted()
        let second = Recording.sampleRate
        var position = 0
        print("LONG: minute, memory in MB, processor in s, phrases")
        for minute in 1...minutes {
            for _ in 0..<60 {
                let piece = (0..<second).map { speech[(position + $0) % speech.count] }
                piece.withUnsafeBufferPointer(sink)
                position += second
                var progress = (heard: setup.core.heard, at: ContinuousClock.now)
                while position - setup.core.heard > 5 * second {
                    try await Task.sleep(for: .milliseconds(5))
                    if setup.core.heard > progress.heard { progress = (setup.core.heard, .now) }
                    guard ContinuousClock.now - progress.at < .seconds(60) else {
                        print("LONG: stuck, heard \(setup.core.heard) of \(position), \(setup.dictation.state)")
                        throw Stuck()
                    }
                }
            }
            let memory = Double(MemoryUse.footprint) / 1_048_576
            let phrases = setup.dictation.state.phrases.count
            print("LONG: \(minute), \(String(format: "%.1f, %.1f", memory, processorTime)), \(phrases)")
        }
    }

    private func report(_ note: Note) {
        let sound = samples("pl").count + 3 * Recording.sampleRate / 2
        let rounds = Int(note.duration) * Recording.sampleRate / sound
        // Each is said once a round.
        for phrase in ["podróży", "hotelu"] {
            let count = note.text.components(separatedBy: phrase).count - 1
            print("LONG: \(phrase) \(count) times in \(rounds) rounds")
            XCTAssertGreaterThanOrEqual(count, rounds * 95 / 100, phrase)
        }
        print("LONG: \(note.text.split { $0.isWhitespace }.count) words")
    }

    private var processorTime: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let seconds = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec
        return Double(seconds) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private func samples(_ name: String) -> [Float] {
        let file = Bundle(for: Self.self).url(forResource: name, withExtension: "wav")!
        let data = Data(try! Data(contentsOf: file).dropFirst(44))
        return data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
    }
}

/// The real recognition, which also tells how far it got.
private final class CountingCore: SpeechCore, @unchecked Sendable {
    private let core: RustSpeechCore
    private let lock = NSLock()
    private var count = 0

    init(root: URL) { core = RustSpeechCore(root: root) }

    var heard: Int { lock.withLock { count } }
    var catalogue: Catalogue { core.catalogue }

    func installedPacks() -> Set<String> { core.installedPacks() }

    func download(_ pack: String, progress: @escaping (Int64, Int64) -> Bool) throws {
        try core.download(pack, progress: progress)
    }

    func remove(_ pack: String) { core.remove(pack) }

    func preload(_ languages: [String]) { core.preload(languages) }

    func unload() { core.unload() }

    func transcribe(_ samples: [Float], languages: [String], vocabulary: [String]) throws -> Transcript {
        try core.transcribe(samples, languages: languages, vocabulary: vocabulary)
    }

    func openStream(languages: [String], vocabulary: [String]) throws -> SpeechStream {
        let stream = try core.openStream(languages: languages, vocabulary: vocabulary)
        return CountingStream(stream: stream) { new in self.lock.withLock { self.count += new } }
    }
}

private final class CountingStream: SpeechStream, @unchecked Sendable {
    private let stream: SpeechStream
    private let count: (Int) -> Void

    init(stream: SpeechStream, count: @escaping (Int) -> Void) {
        self.stream = stream
        self.count = count
    }

    func push(_ samples: [Float]) throws -> StreamUpdate {
        count(samples.count)
        return try stream.push(samples)
    }

    func finish() throws -> Transcript { try stream.finish() }
}
