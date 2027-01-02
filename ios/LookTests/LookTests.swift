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
            "activityForeignResume",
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
            let hasExpanded = springboard.staticTexts["Loquara"].exists
            print("LOOK \(lang) \(state) expanded hasLoquara=\(hasExpanded)")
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
            let hasLocked = springboard.staticTexts["Loquara"].exists
            print("LOOK \(lang) \(state) locked hasLoquara=\(hasLocked)")
            XCUIDevice.shared.press(.home)
            springboard.swipeUp()
            wait(1.5)
        }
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
