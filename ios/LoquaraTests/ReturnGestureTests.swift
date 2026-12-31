import XCTest

@testable import Loquara

final class ReturnGestureTests: XCTestCase {
    func testBeginsAndEndsDark() {
        for time in [0, ReturnGesture.duration] {
            let gesture = ReturnGesture(at: time)
            XCTAssertEqual(gesture.fingerOpacity, 0)
            XCTAssertEqual(gesture.light, 0)
            XCTAssertEqual(gesture.peek, 0, accuracy: 0.001)
        }
    }

    func testLightFollowsTheFingerToTheRight() {
        var last = ReturnGesture(at: 0)
        for step in 1...30 {
            let next = ReturnGesture(at: Double(step) / 10)
            XCTAssertGreaterThanOrEqual(next.finger, last.finger)
            XCTAssertGreaterThanOrEqual(next.head, next.finger)
            last = next
        }
        let still = ReturnGesture(at: ReturnGesture.still)
        XCTAssertEqual(still.fingerOpacity, 1)
        XCTAssertEqual(still.light, 1)
    }
}
