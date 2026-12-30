import XCTest

@MainActor
final class WebMicrophoneTests: XCTestCase {
    func testPageMayRecord() async throws {
        let microphone = WebMicrophone()
        let check = """
            isSecureContext && typeof start === 'function' && typeof AudioWorkletNode === 'function'
                && typeof navigator.mediaDevices?.getUserMedia === 'function'
            """
        var mayRecord = false
        for _ in 0..<100 where !mayRecord {
            try await Task.sleep(for: .milliseconds(100))
            mayRecord = try await microphone.view.evaluateJavaScript(check) as? Bool ?? false
        }
        XCTAssertTrue(mayRecord)
    }

    func testMessagesBecomeEvents() {
        let samples = Data([0, 0, 0, 0x40, 0, 0xC0]).base64EncodedString()
        XCTAssertEqual(MicrophoneEvent(message: ["samples": samples]), .samples([0, 0.5, -0.5]))
        XCTAssertEqual(MicrophoneEvent(message: ["event": "started"]), .started)
        XCTAssertEqual(
            MicrophoneEvent(message: ["event": "stopped", "reason": "interrupted"]),
            .stopped(reason: "interrupted")
        )
        XCTAssertNil(MicrophoneEvent(message: ["event": "stopped", "reason": "requested"]))
        XCTAssertNil(MicrophoneEvent(message: "anything else"))
    }
}
