import XCTest

/// Goes through the first start of an app that was just installed, also when things go wrong. `first-start.sh` does
/// what a test cannot: installs the app, speaks, and takes the internet or the free space away.
final class FirstStartTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FIRST_START"] ?? "/tmp")
    private static let spoken = ["en": "thousands of miles", "pl": "biura podróży"]
    /// The slowed down internet needs less than a minute.
    private static let downloadTime: TimeInterval = 240

    private let app = XCUIApplication(bundleIdentifier: "io.loquara.mobile")
    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var language = "en"
    private var texts: [String: String] = [:]

    override func setUpWithError() throws {
        continueAfterFailure = false
        try prepare("en")
        ask("network slow")
        ask("light")
        ask("fresh")
    }

    override func tearDown() {
        picture("end")
        ask("network on")
        ask("light")
        ask("text large")
    }

    // MARK: - Tests

    func testFromTheFirstScreenToTheFirstWords() throws {
        try walkToTheFirstWords("en")
        // The introduction is over, and stays so.
        app.terminate()
        open()
        XCTAssertTrue(button("record_start").waitForExistence(timeout: 10))
        XCTAssertFalse(title("onboarding_title").exists)

        tap("settings_title")
        let about = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", texts["settings_about"]!))
        for _ in 0..<5 where !(about.firstMatch.exists && about.firstMatch.isHittable) { app.swipeUp() }
        about.firstMatch.tap()
        let again = button("settings_introduction")
        for _ in 0..<5 where !(again.exists && again.isHittable) { app.swipeUp() }
        again.tap()
        expect("onboarding_title")
        // The microphone is allowed by now, so its step is left out. Nothing is downloaded twice.
        tap("common_continue")
        expect("onboarding_languages_title")
        tap("common_continue")
        expect("onboarding_keyboard_title")
        tap("common_back")
        expect("onboarding_languages_title")
        tap("common_continue")
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_try_title")
        tap("onboarding_later")
        XCTAssertTrue(button("record_start").waitForExistence(timeout: 5))
    }

    func testInPolishAtNight() throws {
        ask("dark")
        try prepare("pl")
        try walkToTheFirstWords("pl")
    }

    func testClosedInTheMiddleOfADownload() {
        open()
        tap("common_continue")
        startDownload()
        expect("onboarding_microphone_title")
        allowMicrophone()
        expect("onboarding_keyboard_title")
        wait(for: 15)
        app.terminate()
        let part = Int(ask("part")) ?? 0
        XCTAssertGreaterThan(part, 1_000_000, "nothing is kept")
        open()
        expect("onboarding_keyboard_title")
        let percent = wait(for: 1)
        print("FIRST: closed with \(part) bytes, went on at \(percent)%")
        XCTAssertGreaterThanOrEqual(percent, 14, "it began anew")
        picture("closed-went-on")
        ask("network on")
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_try_title", Self.downloadTime)
    }

    func testNoInternet() {
        ask("network off")
        open()
        tap("common_continue")
        startDownload()
        allowMicrophone()
        XCTAssertTrue(label(texts["error_network"]!).waitForExistence(timeout: 60))
        picture("offline-keyboard")
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_wait_stopped_title", 60)
        picture("offline-trial")

        ask("network slow")
        tap("common_try_again")
        let percent = wait(for: 30)
        // And lost once more, half way.
        ask("network off")
        XCTAssertTrue(label(texts["error_network"]!).waitForExistence(timeout: 90))
        picture("lost-half-way")
        ask("network slow")
        tap("common_try_again")
        let later = wait(for: 1)
        print("FIRST: lost at \(percent)%, went on at \(later)%")
        XCTAssertGreaterThanOrEqual(later, percent, "it began anew")
        ask("network on")
        expect("onboarding_try_title", Self.downloadTime)
    }

    /// Last, as it also cuts off the machine for a while.
    func testZGoesOnByItselfWhenTheInternetIsBack() {
        open()
        tap("common_continue")
        startDownload()
        allowMicrophone()
        let percent = wait(for: 10)
        ask("network down")
        XCTAssertTrue(label(texts["error_network"]!).waitForExistence(timeout: 90))
        ask("network up")
        XCTAssertGreaterThanOrEqual(wait(for: 1, 90), percent, "it began anew")
        ask("network on")
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_try_title", Self.downloadTime)
    }

    func testFullDisk() {
        ask("disk full")
        open()
        tap("common_continue")
        startDownload()
        allowMicrophone()
        XCTAssertTrue(label(texts["error_storage"]!).waitForExistence(timeout: 120))
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_wait_stopped_title", 60)
        picture("disk-full")
        ask("disk free")
        ask("network on")
        tap("common_try_again")
        expect("onboarding_try_title", Self.downloadTime)
    }

    func testRefusedMicrophoneAndSilence() {
        ask("network on")
        open()
        tap("common_continue")
        startDownload()
        expect("onboarding_microphone_title")
        tap("common_continue")
        answer(["Don’t Allow", "Don't Allow"])
        expect("onboarding_keyboard_title")
        tap("onboarding_later")
        tap("common_continue")
        XCTAssertTrue(label(texts["error_microphone_denied"]!).waitForExistence(timeout: Self.downloadTime))
        picture("microphone-refused")
        // As the switch in Settings: iOS closes the app.
        ask("allow")
        open()
        expect("onboarding_try_title")
        button("record_start").tap()
        sleep(5)
        tap("record_finish")
        // Which one depends on how long the machine took to tap.
        let either = [texts["error_no_speech"]!, texts["error_nothing_recognized"]!]
        let heard = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", either)).firstMatch
        XCTAssertTrue(heard.waitForExistence(timeout: 20))
        picture("silence")
        speak()
        expect("onboarding_try_done_title", 60)
    }

    func testWithoutLanguages() {
        open()
        tap("common_continue")
        expect("onboarding_languages_title")
        tap("onboarding_later")
        allowMicrophone()
        tap("onboarding_later")
        tap("common_continue")
        expect("onboarding_no_language_title")
        picture("no-language")
        tap("onboarding_no_language_choose")
        expect("onboarding_languages_title")
        startDownload()
        expect("onboarding_keyboard_title")
    }

    /// Nearly the last, as the keyboard stays on. iOS closes the app when the switches change.
    func testZZKeyboardTurnedOnInSettings() {
        ask("network on")
        open()
        tap("common_continue")
        startDownload()
        allowMicrophone()
        expect("onboarding_keyboard_title")
        tap("common_open_settings")
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15))
        let keyboards = row("Keyboards", in: settings)
        // The simulator does not always open the page of the app, and at first its list of apps is empty.
        for attempt in 0..<4 where !keyboards.waitForExistence(timeout: 8) {
            if attempt > 0 {
                settings.terminate()
                settings.launch()
            }
            for row in [row("Apps", in: settings), settings.buttons["io.loquara.mobile"].firstMatch] {
                // The search field covers the end of the page.
                let end = settings.frame.height * 0.8
                for _ in 0..<8 where !row.exists || row.frame.maxY > end { settings.swipeUp(velocity: .slow) }
                guard row.exists else { break }
                row.tap()
                sleep(4)
            }
        }
        XCTAssertTrue(keyboards.waitForExistence(timeout: 15), settings.debugDescription)
        picture("settings-app")
        keyboards.tap()
        sleep(2)
        for index in 0..<2 {
            let one = settings.switches.element(boundBy: index)
            guard one.waitForExistence(timeout: 5) else { continue }
            one.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            sleep(2)
            if settings.alerts.buttons["Allow"].exists { settings.alerts.buttons["Allow"].tap() }
            sleep(1)
        }
        picture("settings-keyboards")
        print("FIRST: after the switches the app is in state \(app.state.rawValue)")
        app.activate()
        // Only the keyboard can tell that it has full access, so it has to appear first.
        expect("onboarding_ios_keyboard_access_title", 15)
        picture("keyboard-access")
        tap("onboarding_later")
        expect("onboarding_ios_button_title")
    }

    /// The app stays where it is, and the words arrive in its own field. The keyboard stays on, so this is the very last.
    func testZZZKeyboardInItsOwnApp() {
        ask("network on")
        ask("keyboard")
        open()
        tap("common_continue")
        startDownload()
        allowMicrophone()
        expect("onboarding_ios_keyboard_access_title")
        app.textFields.firstMatch.exists ? app.textFields.firstMatch.tap() : app.textViews.firstMatch.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 10) { app.textFields.firstMatch.tap() }
        print("FIRST: a keyboard is on the screen: \(app.keyboards.firstMatch.waitForExistence(timeout: 10))")
        for _ in 0..<5 where !title("onboarding_ios_keyboard_try_title").waitForExistence(timeout: 4) {
            picture("keyboard-next")
            let next = app.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', 'Emoji'}")).firstMatch
            guard next.exists else { continue }
            next.press(forDuration: 1.5)
            picture("keyboard-list")
            let ours = app.tables.cells.matching(NSPredicate(format: "label CONTAINS 'Loquara'")).firstMatch
            if ours.waitForExistence(timeout: 3) { ours.tap() } else { next.tap() }
        }
        expect("onboarding_ios_keyboard_try_title")
        picture("keyboard-on")
        let ready = label(texts["onboarding_ios_keyboard_try_body"]!)
        XCTAssertTrue(ready.waitForExistence(timeout: Self.downloadTime), "the language is not ready")

        button("record_start").tap()
        ask("say \(language)")
        sleep(8)
        picture("keyboard-speaking")
        XCTAssertTrue(title("onboarding_ios_keyboard_try_title").exists, "the field is gone")
        tap("record_finish")
        ask("quiet")
        let isDone = label(texts["onboarding_ios_keyboard_done"]!).waitForExistence(timeout: 60)
        picture("keyboard-done")
        XCTAssertTrue(isDone, app.debugDescription)
        tap("common_continue")
        expect("onboarding_ios_button_title")
    }

    func testLargeText() throws {
        ask("text accessibility-extra-large")
        try prepare("pl")
        open()
        expect("onboarding_title")
        picture("large-1-welcome")
        tap("common_continue")
        picture("large-2-languages")
        startDownload()
        picture("large-3-microphone")
        allowMicrophone()
        expect("onboarding_keyboard_title")
        picture("large-4-keyboard")
        tap("onboarding_later")
        expect("onboarding_ios_button_title")
        picture("large-5-button")
        tap("common_continue")
        ask("network on")
        expect("onboarding_try_title", Self.downloadTime)
        picture("large-6-trial")
        tap("onboarding_later")
        XCTAssertTrue(button("record_start").waitForExistence(timeout: 5))
    }

    // MARK: - Steps

    private func walkToTheFirstWords(_ name: String) throws {
        open()
        expect("onboarding_title")
        picture("\(name)-1-welcome")
        tap("common_continue")
        expect("onboarding_languages_title")
        picture("\(name)-2-languages")
        startDownload()
        expect("onboarding_microphone_title")
        sleep(2)
        picture("\(name)-3-microphone")
        tap("common_continue")
        sleep(1)
        picture("\(name)-3-microphone-asked")
        answer(["Allow", "Pozwól", "OK"])
        expect("onboarding_keyboard_title")
        sleep(1)
        picture("\(name)-4-keyboard")
        tap("onboarding_later")
        expect("onboarding_ios_button_title")
        sleep(1)
        picture("\(name)-5-button")
        tap("common_continue")
        expect("onboarding_wait_title")
        sleep(4)
        picture("\(name)-6-waiting")
        ask("network on")
        expect("onboarding_try_title", Self.downloadTime)
        sleep(1)
        picture("\(name)-7-ready")
        speak("\(name)-8-speaking")
        // The machine may be busy.
        expect("onboarding_try_done_title", 60)
        let words = label(containing: Self.spoken[language]!)
        XCTAssertTrue(words.waitForExistence(timeout: 5), app.debugDescription)
        sleep(2)
        picture("\(name)-9-done")
        tap("record_finish")
        XCTAssertTrue(button("record_start").waitForExistence(timeout: 5))
        XCTAssertTrue(label(containing: Self.spoken[language]!).waitForExistence(timeout: 5), "no note")
        picture("\(name)-10-notes")
    }

    private func startDownload() {
        let prefix = texts["onboarding_download"]!.components(separatedBy: "{")[0]
        let download = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
    }

    private func allowMicrophone() {
        expect("onboarding_microphone_title")
        tap("common_continue")
        answer(["Allow", "Pozwól", "OK"])
    }

    private func answer(_ names: [String]) {
        let answer = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15), system.debugDescription)
        answer.tap()
    }

    /// Until the words are on the screen.
    private func speak(_ name: String? = nil) {
        button("record_start").tap()
        ask("say \(language)")
        let isHeard = label(containing: Self.spoken[language]!).waitForExistence(timeout: 60)
        if let name { picture(name) }
        tap("record_finish")
        ask("quiet")
        XCTAssertTrue(isHeard, "no words while speaking")
    }

    /// Until the download has come this far, in percent. Returns how far it is.
    @discardableResult
    private func wait(for percent: Int, _ timeout: TimeInterval = 120) -> Int {
        let prefix = texts["languages_downloading"]!.components(separatedBy: "{")[0]
        let status = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        let end = Date() + timeout
        while Date() < end {
            if status.exists, let now = Int(status.label.filter(\.isNumber)), now >= percent { return now }
            usleep(200_000)
        }
        XCTFail("the download did not reach \(percent)%")
        return 0
    }

    // MARK: - Tools

    private func prepare(_ language: String) throws {
        self.language = language
        let file = Self.folder.appendingPathComponent("\(language).json")
        texts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }

    private func open() {
        let region = language == "pl" ? "pl_PL" : "en_US"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", region]
        app.launch()
    }

    /// Asks `first-start.sh` for something and waits until it is done.
    @discardableResult
    private func ask(_ what: String) -> String {
        let answer = Self.folder.appendingPathComponent("answer")
        try? FileManager.default.removeItem(at: answer)
        try? Data(what.utf8).write(to: Self.folder.appendingPathComponent("ask"), options: .atomic)
        // Now and then the machine is busy for minutes.
        for _ in 0..<3_000 {
            if let text = try? String(contentsOf: answer, encoding: .utf8) {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            usleep(100_000)
        }
        XCTFail("no answer to \(what)")
        return ""
    }

    private func title(_ key: String) -> XCUIElement { app.staticTexts[texts[key]!].firstMatch }

    private func button(_ key: String) -> XCUIElement { app.buttons[texts[key]!].firstMatch }

    private func row(_ name: String, in settings: XCUIApplication) -> XCUIElement {
        settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func label(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    private func label(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func expect(_ key: String, _ timeout: TimeInterval = 10) {
        XCTAssertTrue(title(key).waitForExistence(timeout: timeout), "missing \(key)\n\(app.debugDescription)")
    }

    private func tap(_ key: String) {
        let button = button(key)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "missing \(key)\n\(app.debugDescription)")
        button.tap()
    }

    private func picture(_ name: String) {
        // A step may still be fading in.
        usleep(600_000)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
