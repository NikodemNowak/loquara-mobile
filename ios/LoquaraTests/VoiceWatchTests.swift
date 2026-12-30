import XCTest

@testable import Loquara

final class VoiceWatchTests: XCTestCase {
    func testFollowsTheVoiceCalmly() {
        var watch = VoiceWatch()
        let start = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(watch.hasChanged([0.05], now: start))
        XCTAssertTrue(watch.hasChanged([0.05, 0.5], now: start))
        XCTAssertTrue(watch.isHeard)
        XCTAssertFalse(watch.hasChanged([0.05, 0.05, 0.05], now: start + 1), "only a breath")
        XCTAssertTrue(watch.hasChanged([0.05, 0.05, 0.05], now: start + 1.6))
        XCTAssertFalse(watch.isHeard)
        XCTAssertFalse(watch.hasChanged([0.5], now: start + 2), "too soon")
        XCTAssertTrue(watch.hasChanged([0.5], now: start + 2.7))
    }
}
