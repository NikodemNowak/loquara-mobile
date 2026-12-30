import XCTest

@testable import Loquara

final class SharedStateTests: XCTestCase {
    private let state = SharedState(defaults: Sandbox().defaults)
    private let start = Date(timeIntervalSince1970: 1000)

    private let field = TextTarget(keyboard: UUID(), document: UUID())

    private func dictate(for target: TextTarget?) {
        state.pending.expect(target)
        state.pending.offer("hello", now: start)
    }

    func testTextIsHandedOutOnce() {
        dictate(for: field)
        XCTAssertEqual(state.pending.take(at: field, now: start + 10), "hello")
        XCTAssertNil(state.pending.take(at: field, now: start + 10))
    }

    func testTextDictatedOutsideTheKeyboardStaysANote() {
        dictate(for: nil)
        XCTAssertNil(state.pending.take(at: field, now: start))
        state.pending.offer("no dictation began", now: start)
        XCTAssertNil(state.pending.take(at: field, now: start))
    }

    func testNewDictationReplacesTextThatWasNotInserted() {
        dictate(for: field)
        state.pending.expect(nil)
        XCTAssertNil(state.pending.take(at: field, now: start))
    }

    func testOldDeletedOrClearedTextIsNotHandedOut() {
        dictate(for: field)
        XCTAssertNil(state.pending.take(at: field, now: start + PendingText.maxAge + 1))
        dictate(for: field)
        state.pending.forget("hello")
        XCTAssertNil(state.pending.take(at: field, now: start))
        dictate(for: field)
        state.pending.clear()
        XCTAssertNil(state.pending.take(at: field, now: start))
        dictate(for: field)
        state.pending.forget("another note")
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello")
    }

    func testRequestCountsOnceWhileFresh() {
        XCTAssertFalse(state.toggleRequest.take())
        state.toggleRequest.leave(now: start)
        XCTAssertTrue(state.toggleRequest.take(now: start + 29))
        XCTAssertFalse(state.toggleRequest.take(now: start + 29))
        state.keyboardRequest.leave(for: field, now: start)
        XCTAssertNil(state.keyboardRequest.take(now: start + 11))
        state.keyboardRequest.leave(for: field, now: start)
        XCTAssertEqual(state.keyboardRequest.take(now: start + 9), field)
        XCTAssertNil(state.keyboardRequest.take(now: start + 9))
    }

    func testTextAppearsByItselfOnlyWhereItWasMeantFor() {
        let elsewhere = TextTarget(keyboard: UUID(), document: UUID())
        dictate(for: field)
        XCTAssertNil(state.pending.take(at: elsewhere, now: start))
        XCTAssertNil(state.pending.take(at: TextTarget(), now: start))
        XCTAssertTrue(state.pending.isWaiting(now: start))
        XCTAssertFalse(state.pending.isWaiting(now: start + PendingText.maxAge + 1))
        XCTAssertEqual(state.pending.takeAnywhere(now: start), "hello", "the user asked for it")
        XCTAssertFalse(state.pending.isWaiting(now: start))

        dictate(for: TextTarget(document: field.document))
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello", "the same field")
        dictate(for: TextTarget(keyboard: field.keyboard))
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello", "the same keyboard")
        dictate(for: TextTarget())
        XCTAssertNil(state.pending.take(at: TextTarget(), now: start), "iOS does not name the field")
    }

    func testKeyboardFinishingADictationFromElsewhereGetsItsTextOnce() {
        state.pending.expect(nil)
        state.pending.expect(field)
        state.pending.offer("hello", now: start)
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello")
        state.pending.offer("hello", now: start)
        XCTAssertNil(state.pending.take(at: field, now: start))
    }

    func testStatusOfAClosedAppDoesNotCount() {
        for status in [DictationStatus(phase: .recording), DictationStatus(isStandingBy: true)] {
            XCTAssertEqual(status.ifAlive(true), status)
            XCTAssertEqual(status.ifAlive(false), DictationStatus())
        }
        let paused = DictationStatus(phase: .recording, isPaused: true)
        XCTAssertEqual(paused.ifAlive(false), paused, "iOS suspends the app during a call")
        let failed = DictationStatus(error: .noSpeech)
        XCTAssertEqual(failed.ifAlive(false), failed)
    }

    func testStatusAndLanguagesReachTheOtherProcess() {
        XCTAssertEqual(state.status, DictationStatus())
        state.status = DictationStatus(phase: .idle, error: .noSpeech)
        state.languages = testCatalogue.languages
        let keyboard = SharedState(defaults: state.defaults)
        XCTAssertEqual(keyboard.status, DictationStatus(phase: .idle, error: .noSpeech))
        XCTAssertEqual(keyboard.languages, testCatalogue.languages)
    }
}
