import XCTest

@testable import Loquara

final class TakeTests: XCTestCase {
    private let folder = RecordingFolder(url: Sandbox().folder.appending(path: "recordings"))
    private let worker = Worker("test")
    private let second = [Float](repeating: 0.5, count: Recording.sampleRate)

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Take.Event] = []

        func add(_ event: Take.Event) { lock.withLock { all.append(event) } }

        func count(where matches: (Take.Event) -> Bool) -> Int { lock.withLock { all.filter(matches).count } }
    }

    func testRecognizesEverythingOnce() async throws {
        let stream = FakeStream(phrases: ["One.", "Two."])
        let take = Take(recording: folder.begin(), recognition: worker, openStream: { stream })
        for _ in 0..<3 { take.append(second) }
        let transcript = try await take.finish()
        XCTAssertEqual(transcript.text, "One. Two.")
        XCTAssertEqual(stream.heard, 3 * second.count)
        XCTAssertEqual(take.recording.duration, 3)
        take.append(second)
        take.discard()
        XCTAssertEqual(folder.leftovers(now: .now + 60).count, 0)
    }

    func testBrokenRecognizerStartsOverAtTheEnd() async throws {
        let streams = Streams([FakeStream(phrases: ["Lost."], failsAfter: 0), FakeStream(phrases: ["Found."])])
        let take = Take(recording: folder.begin(), recognition: worker, openStream: streams.next)
        take.append(second)
        let transcript = try await take.finish()
        XCTAssertEqual(transcript.text, "Found.")
    }

    func testDiscardedTakeLeavesNoFileAndCanBeRestored() async throws {
        let stream = FakeStream(phrases: ["One.", "Two."])
        let take = Take(recording: folder.begin(), recognition: worker, openStream: { stream })
        for _ in 0..<3 { take.append(second) }
        take.hold()
        XCTAssertEqual(folder.ids, [])
        take.append(second)
        take.restore()
        let transcript = try await take.finish()
        XCTAssertEqual(transcript.text, "One. Two.")
        XCTAssertEqual(stream.heard, 3 * second.count, "nothing after it was discarded")
        XCTAssertEqual(folder.leftovers(now: .now + 60).first?.count, 3 * second.count, "safe from a crash again")
        take.discard()
        XCTAssertEqual(folder.ids, [])
    }

    func testRecordingStaysWhenRecognitionFailsTwice() async {
        let take = Take(
            recording: folder.begin(),
            recognition: worker,
            openStream: { throw RecognitionFailure(reason: "no model") }
        )
        take.append(second)
        do {
            _ = try await take.finish()
            XCTFail("there is no model")
        } catch {
            XCTAssertEqual(folder.leftovers(now: .now + 60).first?.count, second.count)
        }
    }

    func testEndsAtTheLimit() async throws {
        let events = Events()
        let stream = FakeStream(phrases: [])
        let take = Take(
            recording: folder.begin(),
            recognition: worker,
            maxSamples: 20_000,
            openStream: { stream },
            report: { events.add($0) }
        )
        for _ in 0..<3 { take.append(second) }
        _ = try await take.finish()
        XCTAssertEqual(take.recording.count, 20_000)
        XCTAssertEqual(stream.heard, 20_000)
        XCTAssertEqual(events.count { if case .full = $0 { true } else { false } }, 1)
    }

    func testDeadMicrophoneIsNoticed() async throws {
        let events = Events()
        let take = Take(
            recording: folder.begin(),
            recognition: worker,
            openStream: { FakeStream(phrases: []) },
            report: { events.add($0) }
        )
        take.append([Float](repeating: 0, count: SilenceDetector.atStart))
        _ = try await take.finish()
        XCTAssertEqual(events.count { if case .advice(.silent) = $0 { true } else { false } }, 1)
    }

    private final class Streams: @unchecked Sendable {
        private var streams: [FakeStream]

        init(_ streams: [FakeStream]) { self.streams = streams }

        @Sendable func next() throws -> SpeechStream { streams.removeFirst() }
    }
}

final class RecordingTests: XCTestCase {
    private let folder = RecordingFolder(url: Sandbox().folder.appending(path: "recordings"))
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testReadsWhatWasWrittenAlsoAfterARestart() {
        let recording = folder.begin(now: start)
        recording.append([0, 0.5])
        recording.append([Float](repeating: -1, count: 10_000))
        XCTAssertEqual(recording.read(from: 0, limit: 3).map { ($0 * 2).rounded() / 2 }, [0, 0.5, -1])
        XCTAssertEqual(recording.read(from: 10_000, limit: 100).count, 2)
        XCTAssertEqual(recording.read(from: 10_002, limit: 100), [])

        let found = folder.leftovers(now: .now + 60)
        XCTAssertEqual(found.map(\.count), [10_002])
        XCTAssertEqual(found.first?.startedAt, start)
    }

    func testOnlyQuietRecordingsLongEnoughAreLeftOver() {
        folder.begin(now: start).append([0.5])
        folder.begin(now: start + 1).append([Float](repeating: 0.5, count: 16_000))
        XCTAssertEqual(folder.leftovers().count, 0)
        XCTAssertEqual(folder.leftovers(now: .now + 60).map(\.count), [16_000])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.path()).count, 1)
    }

    func testSoundWithAnUnknownNameIsDeleted() throws {
        _ = folder.begin(now: start)
        let active = folder.begin(now: start + 1)
        try Data(count: 64_000).write(to: folder.url.appending(path: "1767110400000-0.pcm"))
        try Data(count: 64_000).write(to: folder.url.appending(path: "whatever.pcm"))
        XCTAssertEqual(folder.leftovers().count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.path()).count, 4, "too young")
        XCTAssertEqual(folder.leftovers(now: .now + 60, except: active.id).count, 0)
        XCTAssertEqual(folder.ids, [active.id])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.url.path()).count, 1)
    }

    func testRecordingThatEndsTheProcessIsGivenUp() {
        folder.begin(now: start).append([Float](repeating: 0.5, count: 16_000))
        for _ in 0..<RecordingFolder.maxAttempts {
            let recording = folder.leftovers(now: .now + 60).first
            recording?.beginAttempt()
            recording?.cancelAttempt()
            recording?.beginAttempt()
            XCTAssertNotNil(recording)
        }
        XCTAssertEqual(folder.leftovers(now: .now + 60).count, 0)
    }
}

final class SegmentStreamTests: XCTestCase {
    func testCutsWhereItIsQuietAndKeepsTheLanguage() throws {
        let core = FakeSpeechCore()
        core.transcript = Transcript(text: " Cześć. ", language: "pl")
        let stream = SegmentStream(core: core, languages: ["pl", "en"], vocabulary: [])
        let rate = Recording.sampleRate
        var speech = [Float](repeating: 0.5, count: 25 * rate)
        for index in 15 * rate..<16 * rate { speech[index] = 0 }

        XCTAssertEqual(try stream.push(Array(speech[..<(19 * rate)])), StreamUpdate())
        XCTAssertEqual(try stream.push(Array(speech[(19 * rate)...])).phrases, ["Cześć."])
        XCTAssertEqual(core.heardLanguages, ["pl", "en"])
        XCTAssertEqual(Double(core.heardSamples) / Double(rate), 15.5, accuracy: 0.5)

        XCTAssertEqual(try stream.finish(), Transcript(text: "Cześć. Cześć.", language: "pl"))
        XCTAssertEqual(core.heardLanguages, ["pl"])
    }

    func testSilenceMakesNoText() throws {
        let stream = SegmentStream(core: FakeSpeechCore(), languages: ["pl"], vocabulary: [])
        XCTAssertEqual(try stream.finish(), Transcript())
    }
}

final class SoundTests: XCTestCase {
    func testMeasuresLoudnessAtASteadyRate() {
        var meter = LevelMeter()
        XCTAssertEqual(meter.measure([Float](repeating: 1, count: 500)), [])
        XCTAssertEqual(meter.measure([Float](repeating: 1, count: 100)), [1])
        XCTAssertEqual(meter.measure([Float](repeating: 0, count: 5 * 533)).suffix(4), [0, 0, 0, 0])
    }

    func testSilenceIsAMicrophoneThatDeliversNothing() {
        var silence = SilenceDetector()
        silence.hear([Float](repeating: 0, count: SilenceDetector.atStart - 1))
        XCTAssertFalse(silence.isSilent)
        silence.hear([0])
        XCTAssertTrue(silence.isSilent)
        silence.hear([0, 0.0001, 0])
        XCTAssertFalse(silence.isSilent)
        silence.hear([Float](repeating: 0, count: SilenceDetector.atStart))
        XCTAssertFalse(silence.isSilent, "headsets may be silent between words")
        silence.hear([Float](repeating: 0, count: SilenceDetector.later))
        XCTAssertTrue(silence.isSilent)
    }

    func testPhoneReplacesAHeadsetThatHearsBadly() {
        let start = Date(timeIntervalSince1970: 0)
        var watch = AdviceWatch()
        XCTAssertFalse(watch.shouldSwitch(.silent, now: start))
        XCTAssertFalse(watch.shouldSwitch(nil, now: start + 0.9))
        XCTAssertFalse(watch.shouldSwitch(.silent, now: start + 2))
        XCTAssertTrue(watch.shouldSwitch(.silent, now: start + 3))
        XCTAssertFalse(watch.shouldSwitch(.silent, now: start + 9), "only once")

        watch = AdviceWatch()
        XCTAssertFalse(watch.shouldSwitch(.tooNoisy, now: start))
        XCTAssertFalse(watch.shouldSwitch(.tooQuiet, now: start + 4))
        XCTAssertTrue(watch.shouldSwitch(.tooNoisy, now: start + 5))
    }
}

final class LiveSignalTests: XCTestCase {
    private let file = Sandbox().folder.appending(path: "signal")

    func testLevelsReachTheOtherProcess() {
        let app = LiveSignal(file: file)
        let keyboard = LiveSignal(file: file)
        var seen: UInt32 = 0
        app.add([0.1, 0.2])
        XCTAssertEqual(keyboard.levels(after: &seen), [0.1, 0.2])
        XCTAssertEqual(keyboard.levels(after: &seen), [])
        app.add([0.3])
        XCTAssertEqual(keyboard.levels(after: &seen), [0.3])
        app.add([Float](repeating: 0.5, count: 100))
        XCTAssertEqual(keyboard.levels(after: &seen).count, 64, "older ones are gone")
    }

    func testDamagedValuesDecideNothing() throws {
        let app = LiveSignal(file: file)
        app.beat()
        app.add([.nan, 7, -1])
        var seen: UInt32 = 0
        XCTAssertEqual(app.levels(after: &seen), [0, 1, 0])
        XCTAssertTrue(app.isAlive)

        // Half of the sign of life is of another moment.
        let handle = try FileHandle(forWritingTo: file)
        let now = Date.now.timeIntervalSince1970 + 1
        try handle.write(contentsOf: withUnsafeBytes(of: now) { Data($0) })
        try handle.close()
        XCTAssertFalse(app.isAlive)
        app.beat()
        XCTAssertTrue(app.isAlive)
    }

    func testRelayReplacesTheSharedFile() {
        let name = "io.loquara.tests." + UUID().uuidString
        let app = LiveSignal(file: file, relay: SignalRelay(name: name))
        let keyboard = LiveSignal(file: Sandbox().folder.appending(path: "signal"), relay: SignalRelay(name: name))
        XCTAssertFalse(keyboard.isAlive)
        app.beat()
        XCTAssertTrue(keyboard.isAlive)
        XCTAssertFalse(keyboard.isAlive(at: .now + LiveSignal.patience + 0.1))
        var seen: UInt32 = 0
        app.add([0, 1])
        XCTAssertEqual(keyboard.levels(after: &seen), [0, 1])
        XCTAssertEqual(keyboard.levels(after: &seen), [])
        app.add([.nan, 7, -1, 0, 1, 1])
        XCTAssertEqual(keyboard.levels(after: &seen), [0, 0, 1, 1], "older ones are gone")
        XCTAssertEqual(keyboard.levelCount, 8)
    }

    func testClosedAppIsNoticed() {
        let app = LiveSignal(file: file)
        let keyboard = LiveSignal(file: file)
        XCTAssertFalse(keyboard.isAlive)
        app.startBeating()
        XCTAssertTrue(keyboard.isAlive)
        app.stopBeating()
        XCTAssertFalse(keyboard.isAlive(at: .now + LiveSignal.patience + 0.1))
    }
}

final class StyledTextTests: XCTestCase {
    func testMessageHasNoLastFullStop() {
        XCTAssertEqual(TextStyle.message.apply(to: "Hi. See you."), "Hi. See you")
        XCTAssertEqual(TextStyle.message.apply(to: "你好。"), "你好")
        for text in ["Really?", "Well...", "", "No stop"] { XCTAssertEqual(TextStyle.message.apply(to: text), text) }
    }

    func testListHasASentencePerLine() {
        XCTAssertEqual(TextStyle.list.apply(to: "Buy milk. Call Anna! Why?"), "- Buy milk.\n- Call Anna!\n- Why?")
        XCTAssertEqual(TextStyle.list.apply(to: " "), "")
    }

    func testTextIsSeparatedFromWhatIsThere() {
        XCTAssertEqual(TextStyle.plain.insertion(of: "a.", after: nil), "a.")
        XCTAssertEqual(TextStyle.plain.insertion(of: "a.", after: "b"), " a.")
        XCTAssertEqual(TextStyle.plain.insertion(of: "a.", after: "\n"), "a.")
        XCTAssertEqual(TextStyle.list.insertion(of: "a.", after: " "), "\n- a.")
        XCTAssertEqual(TextStyle.list.insertion(of: "a.", after: "\n"), "- a.")
    }
}

final class AppGroupTests: XCTestCase {
    func testGroupsAreReadFromAProfile() throws {
        let file = Sandbox().folder.appending(path: "embedded.mobileprovision")
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Entitlements</key><dict>
            <key>com.apple.security.application-groups</key><array><string>group.io.loquara.mobile.TEAM</string></array>
            </dict></dict></plist>
            """
        try (Data([0x30, 0x82, 0xFF]) + Data(plist.utf8) + Data([0xFE, 0x00])).write(to: file)
        XCTAssertEqual(AppGroup.groups(in: file), ["group.io.loquara.mobile.TEAM"])
        XCTAssertEqual(AppGroup.groups(in: file.appending(path: "missing")), [])
    }
}
