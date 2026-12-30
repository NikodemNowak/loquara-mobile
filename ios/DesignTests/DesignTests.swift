import XCTest

/// Takes pictures of the app in prepared states. Not a part of the usual tests.
final class DesignTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "io.loquara.mobile")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let look = ProcessInfo.processInfo.environment["LOOK"] ?? "dark"
    private var late: [(String, XCUIScreenshot)] = []

    override func setUp() { continueAfterFailure = true }

    private func snap(_ name: String) { keep(XCUIScreen.main.screenshot(), name) }

    private func keep(_ shot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(look)_\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(_ demo: String, polish: Bool = true) {
        app.terminate()
        let language = polish ? ["-AppleLanguages", "(pl)", "-AppleLocale", "pl_PL"] : ["-AppleLanguages", "(en)"]
        app.launchArguments = ["-demo", demo] + language
        app.launch()
    }

    private func wait(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private func button(_ start: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    private func open(_ start: String, _ name: String) {
        let found = button(start)
        guard found.waitForExistence(timeout: 4) else {
            snap("missing")
            print("DESIGN: \(app.debugDescription)")
            return XCTFail("no \(start)")
        }
        found.tap()
        wait(1.2)
        snap(name)
    }

    private func back() {
        app.navigationBars.buttons.firstMatch.tap()
        wait(1)
    }

    func test1Recording() {
        launch("recording")
        for shot in 0..<12 {
            snap("recording_\(shot)")
            wait(0.35)
        }
        wait(1)
        snap("recording_later")
        launch("play")
        wait(13)
        snap("result")
    }

    func test2Screens() {
        launch("notes")
        wait(2)
        snap("notes")
        let idea = button("Pomysł na warsztaty")
        idea.swipeLeft()
        wait(1)
        snap("swipe")
        let plumber = button("Hydraulik")
        let height = plumber.frame.midY
        plumber.swipeLeft()
        wait(1)
        snap("swipe_other")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.maxX - 54, dy: height)).tap()
        wait(1)
        snap("swipe_deleted")
        XCTAssertFalse(plumber.exists)
        app.buttons["Cofnij"].tap()
        wait(1)
        snap("swipe_undone")
        XCTAssertTrue(plumber.exists)
        XCTAssertEqual(plumber.frame.midY, height, accuracy: 2, "the note is back in its place")
        open("Ustawienia", "settings")
        open("Języki", "languages")
        back()
        open("Słownik", "vocabulary")
        back()
        app.swipeUp()
        wait(0.8)
        snap("settings_bottom")
        open("Dyktuj w każdej aplikacji", "anywhere")
        app.swipeUp()
        wait(1)
        snap("anywhere_bottom")
        back()
        back()
        open("Szukaj w notatkach", "search_empty")
        app.typeText("mleko")
        wait(1)
        snap("search")
        open("Anuluj", "search_closed")
        open("Pomysł na warsztaty", "note")
        launch("notes", polish: false)
        wait(2)
        snap("notes_english")
        launch("advice")
        wait(4)
        snap("advice")
        launch("paused")
        wait(8)
        snap("paused")
    }

    func test3Onboarding() {
        launch("onboarding")
        wait(2.5)
        snap("onboarding_1")
        open("Dalej", "onboarding_2")
        let next = button("Pobierz").exists ? "Pobierz" : "Dalej"
        open(next, "onboarding_3")
        button("Zezwól na mikrofon").tap()
        wait(1.5)
        if springboard.alerts.firstMatch.exists {
            springboard.alerts.buttons.element(boundBy: 1).tap()
            wait(1)
        }
        snap("onboarding_4")
        open("Dalej", "onboarding_5")
    }

    /// The demo pauses after 50 seconds, writes after 58 and is done after 66.
    func test4Activity() {
        launch("activity")
        let start = Date.now
        func hold(until second: Double) { wait(max(0, second - Date.now.timeIntervalSince(start))) }
        wait(3)
        XCUIDevice.shared.press(.home)
        wait(7)
        snap("island")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035)).press(forDuration: 1.3)
        wait(6)
        snap("island_expanded")
        XCUIDevice.shared.press(.home)
        wait(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        wait(2)
        XCUIDevice.shared.press(.home)
        wait(3)
        snap("lock_first")
        let allow = NSPredicate(format: "label IN {'Zezwól', 'Zezwalaj', 'Pozwól', 'Allow'}")
        let button = springboard.buttons.matching(allow).firstMatch
        if button.exists { button.tap() } else { print("DESIGN: \(springboard.debugDescription)") }
        wait(3)
        snap("lock")
        hold(until: 54)
        snap("lock_paused")
        hold(until: 62)
        snap("lock_transcribing")
        hold(until: 70)
        snap("lock_done")
    }

    func test8Wave() {
        app.terminate()
        app.launchArguments = ["-demo", "activity", "-waveTrial", ProcessInfo.processInfo.environment["WAVE"] ?? ""]
        app.launch()
        wait(3)
        XCUIDevice.shared.press(.home)
        wait(7)
        snap("island")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035)).press(forDuration: 1.3)
        wait(5)
        snap("expanded")
        XCUIDevice.shared.press(.home)
        wait(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        wait(3)
        snap("locked")
        XCUIDevice.shared.press(.home)
        wait(3)
        snap("woken")
        let allow = NSPredicate(format: "label IN {'Pozwalaj', 'Allow'}")
        let button = springboard.buttons.matching(allow).firstMatch
        print("DESIGN: asks \(button.exists)")
        if button.exists { button.tap() }
        wait(12)
        snap("later")
    }

    func test5LargeText() {
        launch("notes")
        wait(2)
        snap("large_notes")
        open("Ustawienia", "large_settings")
        launch("recording")
        wait(8)
        snap("large_recording")
        launch("onboarding")
        wait(2.5)
        snap("large_onboarding")
    }

    func test6EnableKeyboard() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        wait(3)
        tap(settings, "General")
        tap(settings, "Keyboard")
        let any = settings.descendants(matching: .any)
        let add = any.matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch
        if !add.exists {
            let rows = any.matching(NSPredicate(format: "label BEGINSWITH 'Keyboards'")).allElementsBoundByIndex
            rows.first { $0.exists && $0.frame.minY > 130 }?.tap()
            wait(2)
        }
        if add.waitForExistence(timeout: 5) { add.tap() } else { print("DESIGN: \(settings.debugDescription)") }
        wait(3)
        let row = any.matching(NSPredicate(format: "label BEGINSWITH 'Loquara'")).firstMatch
        if !row.exists { settings.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        wait(3)
        snap("settings_added")
    }

    private func tap(_ target: XCUIApplication, _ label: String) {
        for _ in 0..<4 {
            let found = target.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            if found.waitForExistence(timeout: 2), found.isHittable {
                found.tap()
                return wait(2)
            }
            target.swipeUp()
        }
        print("DESIGN: no \(label)\n\(target.debugDescription)")
    }

    func test7Typing() {
        launch("notes")
        wait(2)
        open("Ustawienia", "steps_settings")
        app.swipeUp()
        wait(0.8)
        open("Dyktuj w każdej aplikacji", "steps")
        let texts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d", 49, 52))
        let field = texts.firstMatch
        guard field.waitForExistence(timeout: 4) else {
            print("DESIGN: \(app.debugDescription)")
            return XCTFail("no trial field")
        }
        field.tap()
        wait(2)
        let microphone = app.buttons["Dyktuj"].firstMatch
        // The system's keyboards have a button named "Dyktuj" as well.
        let own = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Usuń znak'")).firstMatch
        let globe = NSPredicate(format: "label IN {'Dalej', 'Continue'} OR label CONTAINS[c] 'klawiatur' OR label CONTAINS[c] 'keyboard'")
        for _ in 0..<6 where !own.exists {
            app.buttons.matching(globe).firstMatch.tap()
            wait(2)
        }
        snap("typing_1_start")
        guard own.exists else {
            print("DESIGN: \(app.debugDescription)")
            return XCTFail("keyboard not shown")
        }
        type("C", "z", "e", "x")
        type("Usuń znak")
        key("s").press(forDuration: 0.9)
        print("DESIGN: typed=\(value(field))")
        XCTAssertEqual(value(field), "Cześ")
        type("Spacja", "Spacja")
        wait(0.3)
        snap("typing_2_capital")
        type("J", "a", "Cyfry")
        snap("typing_3_numbers")
        type("5", "Symbole")
        snap("typing_4_symbols")
        type("Litery")
        key("Shift").doubleTap()
        wait(0.3)
        snap("typing_5_caps")
        type("A", "B", "Shift")
        print("DESIGN: typed=\(value(field))")
        microphone.tap()
        wait(1)
        snap("typing_6_no_access")
        whileHeld("e", 1.8, "typing_7_accents")
        whileHeld("q", 0.3, "typing_8_balloon")
        key("Usuń znak").press(forDuration: 4)
        print("DESIGN: after delete=\(value(field))")
        wait(1)
        snap("typing_9_deleted")
        for (name, shot) in late { keep(shot, name) }
    }

    private func value(_ field: XCUIElement) -> String { field.value as? String ?? "" }

    private func key(_ label: String) -> XCUIElement {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
        return found.element(boundBy: max(0, found.count - 1))
    }

    private func type(_ labels: String...) {
        for label in labels {
            let found = key(label)
            if found.exists { found.tap() } else { print("DESIGN: no key \(label)") }
        }
    }

    /// The screen while a finger rests on a key.
    private func whileHeld(_ label: String, _ seconds: Double, _ name: String) {
        let held = key(label)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds * 0.8 + 0.3) {
            let shot = XCUIScreen.main.screenshot()
            DispatchQueue.main.async { self.late.append((name, shot)) }
        }
        held.press(forDuration: seconds + 1)
        wait(0.5)
    }
}
