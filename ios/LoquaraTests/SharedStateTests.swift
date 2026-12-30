import XCTest

@testable import Loquara

final class SharedStateTests: XCTestCase {
    private let state = SharedState(defaults: Sandbox().defaults)
    private let start = Date(timeIntervalSince1970: 1000)

    private func dictate(forKeyboard: Bool = true) {
        state.pending.expect(forKeyboard: forKeyboard)
        state.pending.offer("hello", noteID: 1, now: start)
    }

    func testTextIsHandedOutOnce() {
        dictate()
        XCTAssertEqual(state.pending.take(now: start + 10), "hello")
        XCTAssertNil(state.pending.take(now: start + 10))
    }

    func testTextDictatedOutsideTheKeyboardStaysANote() {
        dictate(forKeyboard: false)
        XCTAssertNil(state.pending.take(now: start))
        state.pending.offer("no dictation began", noteID: 2, now: start)
        XCTAssertNil(state.pending.take(now: start))
    }

    func testNewDictationReplacesTextThatWasNotInserted() {
        dictate()
        state.pending.expect(forKeyboard: false)
        XCTAssertNil(state.pending.take(now: start))
    }

    func testOldDeletedOrClearedTextIsNotHandedOut() {
        dictate()
        XCTAssertNil(state.pending.take(now: start + PendingText.maxAge + 1))
        dictate()
        state.pending.forget(noteID: 1)
        XCTAssertNil(state.pending.take(now: start))
        dictate()
        state.pending.clear()
        XCTAssertNil(state.pending.take(now: start))
        dictate()
        state.pending.forget(noteID: 2)
        XCTAssertEqual(state.pending.take(now: start), "hello")
    }

    func testRequestCountsOnceWhileFresh() {
        XCTAssertFalse(state.toggleRequest.take())
        state.toggleRequest.leave(now: start)
        XCTAssertTrue(state.toggleRequest.take(now: start + 29))
        XCTAssertFalse(state.toggleRequest.take(now: start + 29))
        state.keyboardRequest.leave(now: start)
        XCTAssertFalse(state.keyboardRequest.take(now: start + 11))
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
