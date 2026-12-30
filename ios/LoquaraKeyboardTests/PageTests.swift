import JavaScriptCore
import XCTest

/// Runs the scripts of the recording page without a browser.
final class PageTests: XCTestCase {
    private var page = JSContext()!

    override func setUp() {
        startOver()
    }

    private func startOver() {
        page = JSContext()
        page.exceptionHandler = { _, error in XCTFail("\(error!)") }
    }

    private func load(_ script: String) throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: script, withExtension: nil))
        page.evaluateScript(try String(contentsOf: file, encoding: .utf8))
    }

    /// Feeds `signal`, a function of the time in seconds, and returns the samples that come out.
    private func downsample(from rate: Int, seconds: Double, signal: String) throws -> [Int] {
        startOver()
        page.evaluateScript(
            """
            var sampleRate = \(rate), chunks = [], Processor;
            var registerProcessor = (name, type) => { Processor = type; };
            var AudioWorkletProcessor = class {
              port = { postMessage: (buffer) => chunks.push(...new Int16Array(buffer)) };
            };
            """
        )
        try load("downsampler.js")
        page.evaluateScript(
            """
            const signal = \(signal);
            const processor = new Processor({ processorOptions: { rate: 16000, chunkLength: 100 } });
            for (let start = 0; start < \(seconds) * sampleRate; start += 128) {
              processor.process([[Float32Array.from({ length: 128 }, (_, i) => signal((start + i) / sampleRate))]]);
            }
            """
        )
        return page.evaluateScript("chunks").toArray() as? [Int] ?? []
    }

    func testAnyMicrophoneRateBecomes16000() throws {
        for rate in [8_000, 16_000, 24_000, 44_100, 48_000] {
            let samples = try downsample(from: rate, seconds: 1, signal: "() => 0.5")
            XCTAssertEqual(Double(samples.count), 16_000, accuracy: 350, "\(rate)")
            XCTAssertTrue(samples.allSatisfy { $0 == 16_384 }, "\(rate)")
        }
    }

    func testPitchStaysTheSame() throws {
        let samples = try downsample(from: 44_100, seconds: 1, signal: "(t) => Math.sin(2 * Math.PI * 440 * t)")
        let periods = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(periods), 440, accuracy: 5)
    }

    func testTooLoudInputIsClipped() throws {
        let samples = try downsample(from: 16_000, seconds: 0.1, signal: "(t) => (t < 0.05 ? 3 : -3)")
        XCTAssertEqual(Set(samples), [32_767, -32_767])
    }

    private func startRecording() throws {
        page.evaluateScript(
            """
            var now = 0, messages = [], stoppedTracks = 0, worklet;
            var window = globalThis, performance = { now: () => now }, navigator = {};
            var webkit = { messageHandlers: { microphone: { postMessage: (m) => messages.push(m) } } };
            var addEventListener = () => {}, btoa = () => 'AAA=';
            var track = { stop: () => { stoppedTracks += 1; } };
            navigator.mediaDevices = {
              getUserMedia: async () => ({ getTracks: () => [track], getAudioTracks: () => [track] }),
            };
            var node = { connect: (next) => next };
            var AudioWorkletNode = class { port = {}; connect = node.connect; constructor() { worklet = this; } };
            var GainNode = class { connect = node.connect; };
            var AudioContext = class {
              state = 'running';
              audioWorklet = { addModule: async () => {} };
              resume = async () => {};
              close = async () => {};
              createMediaStreamSource = () => node;
            };
            """
        )
        try load("microphone.js")
        page.evaluateScript("void start()")
        XCTAssertEqual(events, ["ready", "started"])
    }

    func testMicrophoneThatOpensAfterDiscardIsClosed() throws {
        try startRecording()
        page.evaluateScript(
            """
            stop(); messages = []; stoppedTracks = 0;
            var open;
            navigator.mediaDevices.getUserMedia = () => new Promise((resolve) => { open = resolve; });
            void start();
            """
        )
        page.evaluateScript("stop()")
        page.evaluateScript("open({ getTracks: () => [track], getAudioTracks: () => [track] })")
        XCTAssertEqual(stoppedTracks, 1)
        XCTAssertEqual(events, ["requested"], "never started")
    }

    private var events: [String] {
        page.evaluateScript("messages.filter((m) => m.event).map((m) => m.reason ?? m.event)")
            .toArray() as? [String] ?? []
    }

    private var chunkCount: Int32 {
        page.evaluateScript("messages.filter((m) => m.samples).length").toInt32()
    }

    private var stoppedTracks: Int32 {
        page.evaluateScript("stoppedTracks").toInt32()
    }

    private func hear(at milliseconds: Int) {
        page.evaluateScript("now = \(milliseconds); worklet.port.onmessage({ data: new ArrayBuffer(2) })")
    }

    func testRecordsForAsLongAsTheKeyboardIsAlive() throws {
        try startRecording()
        for second in 1...10 {
            hear(at: second * 1000)
            page.evaluateScript("beat()")
        }
        XCTAssertEqual(events, ["ready", "started"])
        XCTAssertEqual(chunkCount, 10)
    }

    func testMicrophoneStopsWhenTheKeyboardIsGone() throws {
        try startRecording()
        hear(at: 3000)
        XCTAssertEqual(stoppedTracks, 0)
        hear(at: 3100)
        XCTAssertEqual(stoppedTracks, 1)
        XCTAssertEqual(events.last, "abandoned")
        hear(at: 3200)
        XCTAssertEqual(chunkCount, 1)
    }

    func testFailedMicrophoneStopsInsteadOfDeliveringSilence() throws {
        try startRecording()
        page.evaluateScript("track.readyState = 'ended'")
        hear(at: 100)
        XCTAssertEqual(chunkCount, 0)
        XCTAssertEqual(events.last, "interrupted")
    }

    func testGoesOnAfterAShortInterruption() throws {
        try startRecording()
        page.evaluateScript("var resumed = 0; recording.context.resume = async () => { resumed += 1; }")
        page.evaluateScript("recording.context.state = 'interrupted'; recording.context.onstatechange()")
        page.evaluateScript("now = 2000; beat()")
        XCTAssertEqual(page.evaluateScript("resumed").toInt32(), 2)
        page.evaluateScript("recording.context.state = 'running'; recording.context.onstatechange()")
        page.evaluateScript("now = 9000; beat()")
        XCTAssertEqual(events, ["ready", "started"])
    }

    func testEndsWithALongInterruption() throws {
        try startRecording()
        page.evaluateScript("recording.context.state = 'interrupted'; recording.context.onstatechange()")
        page.evaluateScript("now = 5100; beat()")
        XCTAssertEqual(stoppedTracks, 1)
        XCTAssertEqual(events.last, "interrupted")
    }

    func testLostMicrophoneStops() throws {
        try startRecording()
        page.evaluateScript("track.onended()")
        XCTAssertEqual(stoppedTracks, 1)
        XCTAssertEqual(events.last, "interrupted")
    }
}
