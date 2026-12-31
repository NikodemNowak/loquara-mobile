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
        state.pending.forgetOffer()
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
        let request = SharedState.Start(id: UUID(), target: field)
        state.keyboardRequest.leave(request, now: start)
        XCTAssertNil(state.keyboardRequest.take(now: start + 11))
        state.keyboardRequest.leave(request, now: start)
        XCTAssertEqual(state.keyboardRequest.take(now: start + 9), request)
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

    func testTextDoesNotFollowTheKeyboardIntoAnotherField() {
        dictate(for: field)
        XCTAssertNil(state.pending.take(at: TextTarget(keyboard: field.keyboard, document: UUID()), now: start))
        XCTAssertTrue(state.pending.isWaiting(now: start))
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello")
    }

    func testKeyboardFinishingADictationFromElsewhereGetsItsTextOnce() {
        state.pending.expect(nil)
        state.pending.expect(field)
        state.pending.offer("hello", now: start)
        XCTAssertEqual(state.pending.take(at: field, now: start), "hello")
        state.pending.offer("hello", now: start)
        XCTAssertNil(state.pending.take(at: field, now: start))
    }

    func testOrdersConcernOneDictationForAnyTime() {
        let thrownAway = UUID()
        let finished = UUID()
        state.orders.discard(thrownAway, now: start)
        state.orders.finish(finished, for: field, now: start)
        XCTAssertTrue(state.orders.isDiscarded(thrownAway))
        XCTAssertNil(state.orders.finishTarget(thrownAway, now: start))
        XCTAssertFalse(state.orders.isDiscarded(finished))
        XCTAssertEqual(state.orders.finishTarget(finished, now: start + 1), field)
        XCTAssertEqual(state.orders.finishTarget(finished, now: start + 3600), TextTarget(), "no place by itself")
        XCTAssertFalse(state.orders.isDiscarded(UUID()))

        state.orders.finish(thrownAway, for: field, now: start)
        XCTAssertTrue(state.orders.isDiscarded(thrownAway), "it stays thrown away")

        let later = start + 2 * 24 * 60 * 60
        state.orders.forgetOld(except: [thrownAway], now: start + 60)
        XCTAssertNotNil(state.orders.finishTarget(finished, now: start))
        state.orders.forgetOld(except: [thrownAway], now: later)
        XCTAssertNil(state.orders.finishTarget(finished, now: start))
        XCTAssertTrue(state.orders.isDiscarded(thrownAway), "its recording is still there")
        state.orders.forget(thrownAway)
        XCTAssertFalse(state.orders.isDiscarded(thrownAway))
    }

    func testOnlyALongDictationCanBeRestored() {
        XCTAssertFalse(Discarding.canRestore(recorded: 0))
        XCTAssertFalse(Discarding.canRestore(recorded: 4.99))
        XCTAssertTrue(Discarding.canRestore(recorded: 5))
        XCTAssertEqual(Discarding.restorable, 8)

        let id = UUID()
        let short = DictationStatus(phase: .recording, id: id)
        XCTAssertEqual(short.discarded(until: start), DictationStatus())
        let long = DictationStatus(phase: .recording, id: id, isWorthRestoring: true)
        XCTAssertEqual(long.discarded(until: start), DictationStatus(id: id, restorableUntil: start))
    }

    func testRestoringOverridesDiscarding() {
        let id = UUID()
        state.orders.discard(id, now: start)
        XCTAssertEqual(state.orders.discardedAt(id), start)
        state.orders.restore(id, for: field, now: start + 5)
        XCTAssertFalse(state.orders.isDiscarded(id))
        XCTAssertEqual(state.orders.finishTarget(id, now: start + 6), field)
    }

    func testStatusOfAClosedAppDoesNotCount() {
        let statuses = [
            DictationStatus(phase: .recording), DictationStatus(isStandingBy: true),
            DictationStatus(id: UUID(), restorableUntil: start),
        ]
        for status in statuses {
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
