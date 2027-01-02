import XCTest

final class CursorSlideTests: XCTestCase {
    private func slide(before: String, after: String = "") -> CursorSlide {
        CursorSlide(x: 100, time: 0, before: before, after: after)
    }

    func testASlowFingerGoesOneWholeCharacterAtATime() {
        var slide = slide(before: "ab👨‍👩‍👧")
        let family = "👨‍👩‍👧".utf16.count
        XCTAssertEqual(slide.follow(91, time: 1) { (nil, nil) }.offset, -family)
        XCTAssertEqual(slide.follow(82, time: 2) { (nil, nil) }.offset, -1)
        XCTAssertEqual(slide.follow(91, time: 3) { (nil, nil) }.offset, 1)
    }

    func testAFastFingerGoesFurther() {
        var slide = slide(before: String(repeating: "a", count: 100))
        XCTAssertLessThan(slide.follow(55, time: 0.05) { (nil, nil) }.offset, -5)
    }

    func testRightToLeftTextGoesTheWayItIsSeen() {
        // A finger to the left goes forward through the text.
        var slide = slide(before: "", after: "مرحبا")
        XCTAssertEqual(slide.follow(91, time: 1) { ("", "مرحبا") }.offset, 1)
    }

    func testStopsAtTheEndOfWhatIsKnownWithoutATap() {
        var slide = slide(before: "a")
        let move = slide.follow(109, time: 1) { ("a", "") }
        XCTAssertFalse(move.isKnown)
        XCTAssertEqual(move.offset, 1)
    }
}
