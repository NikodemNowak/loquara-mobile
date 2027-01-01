import XCTest

@testable import Loquara

@MainActor
final class IntroductionTests: XCTestCase {
    private let sandbox = Sandbox()
    private lazy var settings = SettingsStore(file: sandbox.settingsFile)
    private var unneeded: Set<Introduction.Step> = []

    /// As after a start of the app.
    private func introduction() -> Introduction {
        let unneeded = unneeded
        return Introduction(settings: settings, defaults: sandbox.defaults) { !unneeded.contains($0) }
    }

    func testWhoeverOnlyGoesOnSeesEveryStepOnce() {
        let introduction = introduction()
        var seen: [Introduction.Step] = []
        while let step = introduction.step, seen.count < 10 {
            seen.append(step)
            introduction.next()
        }
        XCTAssertEqual(seen, Introduction.Step.allCases)
        XCTAssertTrue(settings.value.onboarded)
        XCTAssertNil(self.introduction().step)
    }

    func testClosingTheAppKeepsThePlace() {
        introduction().next()
        introduction().next()
        XCTAssertEqual(introduction().step, .microphone)
        introduction().back()
        XCTAssertEqual(introduction().step, .languages)
    }

    func testStepsWithNothingToAskAreLeftOutInBothDirections() {
        unneeded = [.microphone, .button]
        let introduction = introduction()
        for _ in 0..<3 { introduction.next() }
        XCTAssertEqual(introduction.step, .trial)
        introduction.back()
        XCTAssertEqual(introduction.step, .keyboard)
        introduction.back()
        XCTAssertEqual(introduction.step, .languages)
        for _ in 0..<3 { introduction.back() }
        XCTAssertEqual(introduction.step, .welcome)
    }

    func testAnUpdateDoesNotShowItAgainButTheSettingsCan() {
        // From the version before.
        sandbox.defaults.set("button", forKey: "onboardingStage")
        settings.update { $0.with(\.onboarded, true) }
        let introduction = introduction()
        XCTAssertNil(introduction.step)
        introduction.next()
        XCTAssertNil(introduction.step)
        introduction.restart()
        XCTAssertEqual(self.introduction().step, .welcome)
        introduction.finish()
        XCTAssertNil(self.introduction().step)
    }

    func testNothingIsDownloadedBeforeTheUserAgrees() {
        // Of an older version.
        settings.update { $0.withLanguage("pl") }
        XCTAssertFalse(introduction().allowsDownloads)
        introduction().onLanguagesChosen()
        XCTAssertTrue(introduction().allowsDownloads, "after iOS closed the app")
        introduction().finish()
        XCTAssertTrue(introduction().allowsDownloads)
    }

    func testTheTrialFollowsTheDictation() {
        func trial(_ state: DictationState = DictationState(), isReady: Bool = true) -> Trial {
            Trial(state, isReady: isReady, hasLanguage: true, earlierNote: 1)
        }
        XCTAssertEqual(Trial(DictationState(), isReady: false, hasLanguage: false), .noLanguage)
        XCTAssertEqual(trial(isReady: false), .waiting)
        XCTAssertEqual(trial(), .ready)
        XCTAssertEqual(Trial(DictationState(), isStarting: true, isReady: true, hasLanguage: true), .speaking)
        XCTAssertEqual(trial(DictationState(phase: .recording)), .speaking)
        XCTAssertEqual(trial(DictationState(phase: .transcribing)), .writing)
        XCTAssertEqual(trial(DictationState(error: .noSpeech)), .ready)
        XCTAssertEqual(trial(DictationState(lastNote: Note(id: 1, text: "before", createdAt: .now))), .ready)
        XCTAssertEqual(trial(DictationState(lastNote: Note(id: 2, text: "now", createdAt: .now))), .done)
        XCTAssertEqual(
            Trial(DictationState(), isReady: true, hasLanguage: true, isRefused: true),
            .refused
        )
    }

    func testTellsHowLongADownloadTakesFromItsSpeed() throws {
        let start = Date(timeIntervalSince1970: 0)
        var estimate = WaitEstimate()
        estimate.follow(.running(done: 10, total: 100), at: start)
        // Too early to tell.
        estimate.follow(.running(done: 20, total: 100), at: start + 1)
        XCTAssertNil(estimate.seconds)
        estimate.follow(.running(done: 30, total: 100), at: start + 10)
        XCTAssertEqual(try XCTUnwrap(estimate.seconds), 35, accuracy: 0.01)
        // Measured anew after a failure and for the next file.
        var next = estimate
        next.follow(.running(done: 40, total: 200), at: start + 11)
        XCTAssertNil(next.seconds)
        estimate.follow(.failed(.network), at: start + 11)
        XCTAssertNil(estimate.seconds)
        XCTAssertNil(WaitEstimate.minutes(35))
        XCTAssertEqual(WaitEstimate.minutes(61), 2)
    }

    func testKnowsWhichPhonesHaveTheActionButton() {
        for model in ["iPhone16,1", "iPhone16,2", "iPhone17,5", "iPhone18,3"] {
            XCTAssertTrue(ActionButton.exists(on: model), model)
        }
        for model in ["iPhone14,7", "iPhone15,4", "iPad16,3", "arm64", ""] {
            XCTAssertFalse(ActionButton.exists(on: model), model)
        }
    }
}
