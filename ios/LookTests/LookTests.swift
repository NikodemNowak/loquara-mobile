import XCTest

final class LookTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "io.loquara.mobile")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() { continueAfterFailure = true }

    private func snap(_ name: String) {
        let folder = ProcessInfo.processInfo.environment["PICTURES"] ?? "/tmp"
        let look = ProcessInfo.processInfo.environment["LOOK"] ?? "x"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: "\(folder)/\(look)-\(name).png"))
    }

    private func wait(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private func launch(_ demo: String, lang: String = "pl") {
        app.terminate()
        let locale = lang == "pl" ? "pl_PL" : "en_US"
        app.launchArguments = ["-demo", demo, "-AppleLanguages", "(\(lang))", "-AppleLocale", locale]
        app.launch()
    }

    func testForeignActivities() {
        let lang = ProcessInfo.processInfo.environment["LANG_CODE"] ?? "pl"
        let states = [
            "activityForeignDone",
            "activityForeignAsk",
            "activityForeignDownloading",
            "activityForeignOffline",
            "activityForeignReading",
            "activityForeignResume",
            "activityForeignFailed",
            "activityForeignAskLong",
            // Again: the first activity after installing may not be drawn yet.
            "activityForeignDone",
        ]
        for (index, state) in states.enumerated() {
            launch(state, lang: lang)
            wait(index == 0 ? 8 : 6)
            XCUIDevice.shared.press(.home)
            wait(3)
            snap("\(lang)-\(state)-1-island")
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035)).press(forDuration: 1.3)
            wait(2.5)
            snap("\(lang)-\(state)-2-expanded")
            XCUIDevice.shared.press(.home)
            wait(1)
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            wait(2.5)
            XCUIDevice.shared.press(.home)
            wait(2.5)
            snap("\(lang)-\(state)-3-locked")
            let allow = NSPredicate(format: "label IN {'Pozwalaj', 'Zawsze pozwalaj', 'Allow', 'Always Allow'}")
            let button = springboard.buttons.matching(allow).firstMatch
            if button.exists { button.tap() }
            wait(2)
            snap("\(lang)-\(state)-4-locked")
            XCUIDevice.shared.press(.home)
            springboard.swipeUp()
            wait(1.5)
        }
    }

    /// From a German recording to the corrected note, with the real engine. Needs the network for the packs.
    func testRealRun() {
        let lang = ProcessInfo.processInfo.environment["LANG_CODE"] ?? "pl"
        guard let wav = ProcessInfo.processInfo.environment["WAV"] else { return }
        app.terminate()
        let locale = lang == "pl" ? "pl_PL" : "en_US"
        app.launchArguments = ["-demo", "real", "-wav", wav, "-AppleLanguages", "(\(lang))", "-AppleLocale", locale]
        let folder = ProcessInfo.processInfo.environment["PICTURES"] ?? "/tmp"
        app.launchArguments += ["-log", "\(folder)/demo.log"]
        app.launch()
        wait(20)
        snap("\(lang)-real-0-start")
        let yes = app.buttons[lang == "pl" ? "Tak, dodaj" : "Yes, add"]
        XCTAssertTrue(yes.waitForExistence(timeout: 180))
        snap("\(lang)-real-1-question")
        yes.tap()
        wait(0.7)
        snap("\(lang)-real-2-downloading")
        XCTAssertTrue(app.buttons[lang == "pl" ? "Cofnij" : "Undo"].waitForExistence(timeout: 180))
        wait(1)
        snap("\(lang)-real-3-corrected")
    }

    func testApp() {
        launch("discarded")
        wait(2.5)
        snap("app-1")
        wait(4)
        snap("app-2-discarded")
        XCTAssertTrue(app.buttons["Przywróć"].exists)
    }

    func testActivity() {
        for state in ["activityDiscarded", "activity"] {
            launch(state)
            wait(4)
            XCUIDevice.shared.press(.home)
            wait(4)
            snap("\(state)-1-island")
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035)).press(forDuration: 1.3)
            wait(3)
            snap("\(state)-2-expanded")
            XCUIDevice.shared.press(.home)
            wait(1)
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            wait(3)
            XCUIDevice.shared.press(.home)
            wait(3)
            snap("\(state)-3-locked")
            let allow = NSPredicate(format: "label IN {'Pozwalaj', 'Zawsze pozwalaj', 'Allow', 'Always Allow'}")
            let button = springboard.buttons.matching(allow).firstMatch
            if button.exists { button.tap() }
            wait(2)
            snap("\(state)-4-locked")
            XCUIDevice.shared.press(.home)
            springboard.swipeUp()
            wait(2)
        }
    }

    func testOpening() {
        launch("activityOpen")
        wait(4)
        XCUIDevice.shared.press(.home)
        for shot in 0..<12 {
            wait(0.7)
            snap("open-\(10 + shot)")
        }
    }
}
