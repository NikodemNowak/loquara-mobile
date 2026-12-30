import XCTest

final class QATests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "io.loquara.mobile")
    let contacts = XCUIApplication(bundleIdentifier: "com.apple.MobileAddressBook")

    override func setUp() { continueAfterFailure = true }

    func snap(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func test1Tabs() {
        app.launch(); sleep(2); snap("home")
        for tab in ["Historia", "Słownik", "Ustawienia"] {
            app.tabBars.buttons[tab].tap(); sleep(3); snap("tab_" + tab)
        }
        app.tabBars.buttons["Dyktowanie"].tap()
        app.staticTexts["Konfiguracja"].firstMatch.tap(); sleep(1); snap("setup")
    }

    func test0UrlAloneDoesNotRecord() {
        app.launch(); sleep(3)
        XCUIDevice.shared.system.open(URL(string: "loquara://record/toggle")!); sleep(3)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if sb.buttons["Open"].exists { sb.buttons["Open"].tap(); sleep(3) }
        snap("foreign_url"); XCTAssertFalse(app.buttons["Stop"].exists, "foreign URL started the microphone")
    }

    func tapText(_ a: XCUIApplication, _ labels: [String]) -> Bool {
        for _ in 0..<4 {
            for l in labels {
                let e = a.descendants(matching: .any).matching(NSPredicate(format: "label == %@", l)).firstMatch
                if e.waitForExistence(timeout: 2), e.isHittable { e.tap(); sleep(2); return true }
            }
            a.swipeUp()
        }
        print("QA: not found \(labels)"); return false
    }

    func test1bEnableKeyboard() {
        let st = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        st.launch(); sleep(3)
        XCTAssertTrue(tapText(st, ["General"]))
        XCTAssertTrue(tapText(st, ["Keyboard"]))
        // The navigation title has the same label, so tap the row by its position.
        st.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 150, dy: st.staticTexts["Text Replacement"].firstMatch.exists ? st.staticTexts["Text Replacement"].firstMatch.frame.midY - 40 : 160)).tap(); sleep(2)
        let rows = st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Keyboards'")).allElementsBoundByIndex
        if !st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch.exists {
            for r in rows where r.exists && r.frame.minY > 130 { r.tap(); sleep(2); break }
        }
        snap("keyboards")
        let addNew = st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch
        XCTAssertTrue(addNew.waitForExistence(timeout: 5)); if addNew.exists { addNew.tap() } else { print("QA: \(st.debugDescription)") }
        sleep(3); if !st.staticTexts["Loquara"].exists { st.swipeUp() }; snap("add_keyboard")
        let any = st.descendants(matching: .any)
        let row = any.matching(NSPredicate(format: "label BEGINSWITH 'Loquara'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); if row.exists { row.tap() }; sleep(3); snap("added")
        let row2 = any.matching(NSPredicate(format: "label CONTAINS 'Loquara'")).firstMatch
        if row2.waitForExistence(timeout: 5) { row2.tap() }; sleep(2)
        let sw = st.switches.firstMatch
        XCTAssertTrue(sw.waitForExistence(timeout: 5))
        if sw.exists { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); sleep(2); if st.alerts.buttons["Allow"].exists { st.alerts.buttons["Allow"].tap() } }
        sleep(2); snap("full_access")
    }

    func test2bIntentColdLaunch() {
        app.terminate(); sleep(1)
        app.launchArguments = ["-qaIntent"]; app.launch()
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 8), "intent on cold launch did not start recording")
        sleep(8); snap("cold_intent_recording")
        XCUIDevice.shared.press(.home); sleep(3); snap("live_activity"); app.activate(); sleep(1)
        if app.buttons["Stop"].exists { app.buttons["Stop"].tap() }
        sleep(3); snap("cold_intent_result")
        XCTAssertTrue(app.buttons["Kopiuj"].exists, "no transcript"); app.launchArguments = []
    }

    func test2HomeRecord() {
        app.launch(); sleep(2)
        app.buttons["Dyktuj"].firstMatch.tap(); sleep(8); snap("home_recording")
        let stop = app.buttons["Zatrzymaj"].firstMatch
        XCTAssertTrue(stop.exists, "recording did not start")
        if stop.exists { stop.tap() }
        sleep(3); snap("home_result")
    }

    func test3ShortcutsIntent() {
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        app.terminate(); shortcuts.launch(); sleep(4); snap("shortcuts")
        for label in ["Continue", "Get Started"] where shortcuts.buttons[label].exists { shortcuts.buttons[label].tap(); sleep(2) }
        let lib = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Loquara'")).firstMatch
        if lib.waitForExistence(timeout: 5) { lib.tap(); sleep(3) }
        snap("shortcuts_loquara")
        let item = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Dyktuj' OR label CONTAINS[c] 'Dyktowanie'")).firstMatch
        if item.waitForExistence(timeout: 4) { item.tap() } else { print("QA: \(shortcuts.debugDescription)") }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "intent did not open the app")
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 8), "intent did not start recording")
        sleep(6); snap("intent_recording")
        if app.buttons["Stop"].exists { app.buttons["Stop"].tap() }
        sleep(3); snap("intent_result")
    }

    func test4Keyboard() {
        contacts.launch(); sleep(3)
        let add = contacts.buttons["Add"].firstMatch
        if add.waitForExistence(timeout: 5) { add.tap() }
        let field = contacts.textFields["First name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6)); field.tap(); sleep(2)
        for l in ["Continue", "OK"] where contacts.buttons[l].exists { contacts.buttons[l].tap() }
        let mic = contacts.buttons["Dyktuj"].firstMatch
        for _ in 0..<4 where !mic.exists {
            for l in ["Next keyboard", "Next Keyboard", "Następna klawiatura", "Emoji"] where contacts.buttons[l].exists { contacts.buttons[l].firstMatch.tap(); break }
            sleep(2)
        }
        snap("keyboard_idle")
        guard mic.exists else { print("QA: \(contacts.debugDescription)"); return XCTFail("keyboard not shown") }
        mic.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "keyboard did not open the app")
        XCTAssertTrue(app.buttons["Stop"].waitForExistence(timeout: 8), "recording did not start"); sleep(5); snap("keyboard_app_recording")
        contacts.activate(); sleep(3); snap("keyboard_back_recording")
        let stop = contacts.buttons["Zatrzymaj dyktowanie"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "keyboard does not know about the recording")
        if stop.exists { stop.tap() }
        sleep(6); snap("keyboard_result")
        let v = contacts.textFields.firstMatch.value as? String ?? ""
        print("QA: field=\(v)")
        XCTAssertEqual(contacts.state, .runningForeground)
        XCTAssertTrue(v.count > 10, "text was not inserted: \(v)")
    }
}
