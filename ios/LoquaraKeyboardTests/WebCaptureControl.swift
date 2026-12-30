import UIKit
import XCTest

/// Temporary: tells whether the silence in a simulator comes from the keyboard or from WebKit.
@MainActor
final class WebCaptureControl: XCTestCase {
    func testPageHearsSoundInAnApp() async throws {
        guard ProcessInfo.processInfo.environment["LOQUARA_LOOPBACK"] != nil else { throw XCTSkip("no sound") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let microphone = WebMicrophone()
        scene.windows.first?.addSubview(microphone.view)
        var peak: Float = 0
        var count = 0
        var events: [String] = []
        microphone.onEvent = {
            if case .samples(let samples) = $0 {
                count += samples.count
                peak = max(peak, samples.map(abs).max() ?? 0)
            } else {
                events.append("\($0)")
            }
        }
        microphone.start()
        try await Task.sleep(for: .seconds(8))
        microphone.stop()
        print("QA: CONTROL page in an app: \(count) samples, peak \(peak), \(events)")
    }
}
