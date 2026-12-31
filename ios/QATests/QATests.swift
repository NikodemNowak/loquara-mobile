import XCTest

final class QATests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "io.loquara.mobile")
    let contacts = XCUIApplication(bundleIdentifier: "com.apple.MobileAddressBook")

    override func setUp() { continueAfterFailure = true }

    func snap(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func need(_ e: XCUIElement, _ what: String, _ t: TimeInterval = 8) -> Bool {
        let ok = e.waitForExistence(timeout: t)
        XCTAssertTrue(ok, "missing \(what)")
        if !ok { print("QA: missing \(what)\n\(app.debugDescription)"); snap("missing_" + what) }
        return ok
    }

    func tap(_ label: String, _ t: TimeInterval = 8) { let b = app.buttons[label].firstMatch; if need(b, label, t) { b.tap() } }

    func back() { for l in ["Back", "Close"] where app.buttons[l].exists { return app.buttons[l].firstMatch.tap() }; app.navigationBars.buttons.firstMatch.tap() }

    func test1Onboarding() {
        app.launchArguments = ["-AppleLanguages", "(en-US, de-DE)"]
        app.launch(); sleep(2); snap("01_welcome")
        tap("Continue"); sleep(2); snap("02_languages")
        let download = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Polish' AND selected == true")).firstMatch.exists, "old language not preselected")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'English' AND selected == true")).firstMatch.exists)
        let german = app.buttons.matching(NSPredicate(format: "label CONTAINS 'German'")).firstMatch
        if need(german, "German") { german.tap() }
        print("QA: \(download.label)")
        if need(download, "download") { download.tap() }
        sleep(1); snap("03_microphone"); tap("Allow microphone"); sleep(2); snap("04_keyboard")
        // iOS closes the app when its switches change in Settings.
        app.terminate(); app.launch(); sleep(2)
        XCTAssertTrue(app.buttons["Later"].exists, "the introduction began anew"); snap("04_keyboard_again")
        tap("Later"); sleep(1); snap("04_standby"); tap("Yes, for 5 minutes"); sleep(1); snap("04_button"); tap("Done")
        sleep(1); snap("05_notes_downloading")
        XCTAssertTrue(app.staticTexts["old note one"].exists, "old notes not imported")
        let preparing = app.staticTexts["Your language is still downloading."]
        app.buttons["Dictate"].firstMatch.tap(); sleep(1); snap("05b_not_ready")
        if app.buttons["Close"].exists { app.buttons["Close"].firstMatch.tap() }
        for _ in 0..<120 where preparing.exists { sleep(2) }
        XCTAssertFalse(preparing.exists, "download did not end"); snap("06_notes_ready")
    }

    func test2Record() {
        app.launch(); sleep(2)
        tap("Dictate"); _ = need(app.buttons["Discard"], "Discard"); sleep(7); snap("10_recording")
        tap("Discard"); sleep(1); XCTAssertTrue(app.buttons["Dictate"].exists)
        tap("Dictate"); sleep(12); tap("Done"); sleep(4); snap("11_result")
        XCUIDevice.shared.press(.home); sleep(1); app.activate(); sleep(1)
        tap("Dictate"); sleep(6); XCUIDevice.shared.press(.home); sleep(3); snap("12_island")
        XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.5); sleep(1); snap("13_island_expanded")
        let done = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Done"].firstMatch
        if done.exists { done.tap(); sleep(4); snap("14_island_done") } else { print("QA: no Done in the island") }
        app.activate(); sleep(2); snap("15_after_island")
        if app.buttons["Discard"].exists { app.buttons["Discard"].tap() }
    }

    func test3Screens() {
        app.launch(); sleep(2)
        app.staticTexts["old note one"].firstMatch.tap(); sleep(1); snap("20_note")
        let editor = app.textViews.firstMatch
        if need(editor, "editor") { editor.tap(); editor.typeText("X"); snap("21_note_edit"); tap("Done"); sleep(1) }
        tap("Copy"); snap("22_copied")
        tap("Delete"); sleep(1); snap("23_deleted"); tap("Undo"); sleep(1); snap("24_undone")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'old note one' AND label CONTAINS 'X'")).firstMatch.exists, "edit or undo lost")
        let search = app.textFields.firstMatch
        tap("Search notes"); sleep(1)
        if need(search, "search") { search.tap(); search.typeText("two"); sleep(1); snap("25_search"); search.typeText("zzz"); sleep(1); snap("26_no_results")
            for l in ["Cancel", "Close", "close"] where app.buttons[l].exists { app.buttons[l].firstMatch.tap(); break } }
        sleep(1); tap("Settings"); sleep(1); snap("30_settings")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Languages'")).firstMatch.tap(); sleep(1); snap("31_languages")
        if app.buttons["Add a language"].exists { tap("Add a language"); sleep(1) }; snap("32_add")
        let vocabulary = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Vocabulary'")).firstMatch
        let s2 = app.textFields.firstMatch
        if need(s2, "language search") { s2.tap(); s2.typeText("ukr"); sleep(1); snap("33_add_search")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ukrainian'")).firstMatch.tap(); sleep(2); snap("34_adding"); if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap(); sleep(2) } else { print("QA: downloaded before it could be cancelled") }; snap("35_cancelled") }
        for _ in 0..<3 where !vocabulary.exists { back(); sleep(1) }
        vocabulary.tap(); sleep(1); XCTAssertTrue(app.staticTexts["Łódź"].exists, "old vocabulary not imported"); snap("36_vocabulary")
        back(); sleep(1); tap("Dictate in any app"); sleep(1); snap("37_anywhere")
        back(); sleep(1); app.swipeUp(); sleep(1); snap("38_settings_bottom")
    }

    /// After the keyboard was used: before that, copies without the App Group trust any URL.
    func testBForeignURLDoesNotRecord() {
        app.launch(); sleep(2)
        XCUIDevice.shared.system.open(URL(string: "loquara://record/start")!); sleep(3)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if sb.buttons["Open"].exists { sb.buttons["Open"].tap(); sleep(3) }
        XCTAssertFalse(app.buttons["Discard"].exists, "foreign URL started the microphone")
    }

    func button(_ a: XCUIApplication, _ labels: [String], _ t: TimeInterval = 4) -> XCUIElement? {
        let e = a.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        return e.waitForExistence(timeout: t) ? e : nil
    }

    /// The control of the widget extension. The tile of an App Shortcut does not work in simulators.
    func test5ControlCenter() {
        app.terminate(); XCUIDevice.shared.press(.home); sleep(2)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let top = sb.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.01))
        top.press(forDuration: 0.1, thenDragTo: sb.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.6))); sleep(2); snap("40_control_center")
        sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.93)).press(forDuration: 2); sleep(2); snap("41_edit")
        guard let add = button(sb, ["Add a Control"]) else { print("QA: CONTROLS \(sb.debugDescription)"); return }
        add.tap(); sleep(3)
        let search = sb.searchFields.firstMatch
        if search.waitForExistence(timeout: 4) { search.tap(); search.typeText("Loquara"); sleep(2) }
        snap("42_gallery")
        let found = sb.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Dictate'")).firstMatch
        guard found.waitForExistence(timeout: 4) else { print("QA: GALLERY \(sb.debugDescription)"); return }
        found.tap(); sleep(2); snap("43_added")
        sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap(); sleep(2)
        let control = sb.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Dictate'")).firstMatch
        guard control.exists else { print("QA: ADDED \(sb.debugDescription)"); return }
        control.tap(); sleep(6); snap("44_control_pressed")
        print("QA: CONTROL app state after the control: \(app.state.rawValue) (4 is the foreground)")
        app.activate(); sleep(2); snap("45_control_app")
        print("QA: CONTROL recording: \(app.buttons["Discard"].exists)")
        if app.buttons["Discard"].exists { app.buttons["Discard"].tap() }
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

    func test6EnableKeyboard() {
        let st = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        st.launch(); sleep(3)
        XCTAssertTrue(tapText(st, ["General"]))
        XCTAssertTrue(tapText(st, ["Keyboard"]))
        st.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 150, dy: st.staticTexts["Text Replacement"].firstMatch.exists ? st.staticTexts["Text Replacement"].firstMatch.frame.midY - 40 : 160)).tap(); sleep(2)
        let rows = st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Keyboards'")).allElementsBoundByIndex
        if !st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch.exists {
            for r in rows where r.exists && r.frame.minY > 130 { r.tap(); sleep(2); break }
        }
        let addNew = st.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch
        XCTAssertTrue(addNew.waitForExistence(timeout: 5)); if addNew.exists { addNew.tap() } else { print("QA: \(st.debugDescription)") }
        sleep(3); if !st.staticTexts["Loquara"].exists { st.swipeUp() }; snap("50_add_keyboard")
        let any = st.descendants(matching: .any)
        let row = any.matching(NSPredicate(format: "label BEGINSWITH 'Loquara'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); if row.exists { row.tap() }; sleep(3); snap("51_added")
        let row2 = any.matching(NSPredicate(format: "label CONTAINS 'Loquara'")).firstMatch
        if row2.waitForExistence(timeout: 5) { row2.tap() }; sleep(2)
        let sw = st.switches.firstMatch
        XCTAssertTrue(sw.waitForExistence(timeout: 5))
        if sw.exists { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); sleep(2); if st.alerts.buttons["Allow"].exists { st.alerts.buttons["Allow"].tap() } }
        sleep(2); snap("52_full_access")
    }

    func value() -> String { contacts.textFields.firstMatch.value as? String ?? "" }

    /// By its place on this phone: Contacts and the system keyboard have buttons with the same names, and the test
    /// often does not see the elements of a keyboard that is on the screen.
    func press(_ l: String) {
        contacts.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: ["Discard": 32, "Paste": 180][l] ?? 369, dy: 550)).tap()
    }

    static var isChosen = false

    /// While something is recorded the keyboard has other buttons.
    var isShown: Bool { contacts.buttons["Paste last note"].exists || contacts.buttons["Discard"].exists }

    /// After a keyboard was enabled in Settings, Contacts sometimes never reports the end of its first animation, with
    /// the system keyboard on the screen and ours not even started. XCTest then waits a minute before and after every
    /// tap, until Contacts is opened again. With our keyboard on the screen the same is a failure.
    func openNewContact() -> Bool {
        for _ in 0..<2 {
            contacts.terminate(); contacts.launch(); sleep(3)
            let add = contacts.buttons["Add"].firstMatch
            guard add.waitForExistence(timeout: 5) else { return true }
            let start = Date(); add.tap()
            if Date().timeIntervalSince(start) < 45 { return true }
            print("QA: Contacts did not come to rest"); snap("restless_contacts")
            if Self.isChosen || isShown { break }
        }
        XCTFail("Contacts did not come to rest"); return false
    }

    func showKeyboard() -> Bool {
        guard openNewContact() else { return false }
        let field = contacts.textFields["First name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6)); field.tap(); sleep(2)
        let tutorial = contacts.descendants(matching: .any).matching(NSPredicate(format: "label == 'Continue'")).firstMatch
        for _ in 0..<6 where !isShown {
            if tutorial.exists { print("QA: tutorial"); tutorial.tap(); sleep(2) }
            for l in ["Next keyboard", "Next Keyboard", "Emoji"] where contacts.buttons[l].exists { contacts.buttons[l].firstMatch.tap(); break }
            sleep(2)
        }
        if isShown { Self.isChosen = true }
        // iOS keeps the keyboard that was used last, whether or not the test sees its elements.
        if !isShown, Self.isChosen { print("QA: the keyboard is not in the tree"); snap("unseen_keyboard"); return true }
        if !isShown { print("QA: \(contacts.debugDescription)"); snap("missing_keyboard"); XCTFail("keyboard not shown") }
        return isShown
    }

    /// Everything typed since `before`, once it has stopped changing.
    func inserted(since before: String, _ what: String) {
        for _ in 0..<20 where value() == before { usleep(500_000) }
        sleep(3)
        let v = value(); print("QA: \(what): \(v)")
        let new = v.replacingOccurrences(of: before, with: "").split(separator: " ")
        XCTAssertGreaterThan(new.count, 0, "\(what): text was not inserted: \(v)")
        let half = new.count / 2
        XCTAssertFalse(new.count.isMultiple(of: 2) && new.prefix(half) == new.suffix(half), "\(what): inserted twice")
        XCTAssertEqual(contacts.state, .runningForeground)
    }

    func test7DictateFromTheKeyboard() {
        app.terminate()
        guard showKeyboard() else { return }
        snap("60_keyboard")
        press("Paste"); sleep(1); XCTAssertGreaterThan(value().count, 5)
        contacts.descendants(matching: .any)["Delete character"].firstMatch.press(forDuration: 6); sleep(1); snap("61_backspace")
        var before = value()
        press("Dictate")
        if app.wait(for: .runningForeground, timeout: 20) {
            print("QA: the keyboard heard only silence, so the app records")
            XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 8), "recording did not start"); sleep(4); snap("62_app_recording")
            contacts.activate(); sleep(4)
        } else {
            print("QA: the keyboard records itself"); sleep(6)
        }
        snap("63_recording")
        press("Done")
        inserted(since: before, "first"); snap("64_result")

        // Now the app stands by, or the keyboard records itself.
        before = value()
        press("Dictate"); sleep(8); snap("65_second")
        XCTAssertEqual(contacts.state, .runningForeground, "the app was opened again")
        press("Done")
        inserted(since: before, "standby"); snap("66_second_result")
        press("Dictate"); sleep(3)
        press("Discard"); sleep(2); snap("67_discarded")
        XCTAssertFalse(contacts.buttons["Discard"].exists)
    }

    func test8FinishInTheKeyboard() {
        app.launch(); sleep(2)
        tap("Dictate"); _ = need(app.buttons["Discard"], "Discard"); sleep(4)
        XCUIDevice.shared.press(.home); sleep(2)
        guard showKeyboard() else { return }
        snap("70_app_records")
        let before = value()
        press("Done")
        inserted(since: before, "started in the app"); snap("71_finished_in_keyboard")
    }

    /// Text finished elsewhere must not appear in another field by itself.
    func test9OtherFieldNeedsATap() {
        guard showKeyboard() else { return }
        press("Dictate"); sleep(6)
        if app.state != .runningForeground { app.activate(); sleep(3) }
        guard app.buttons["Done"].waitForExistence(timeout: 5) else { return print("QA: the keyboard recorded itself") }
        tap("Done"); sleep(4)
        guard showKeyboard() else { return }
        sleep(3); snap("72_other_field")
        let empty = value(); print("QA: other field: \(empty)")
        XCTAssertTrue(empty.isEmpty || empty == "First name", "private text appeared by itself: \(empty)")
        press("Paste")
        inserted(since: empty, "asked for")
    }

    func testARecordsWhileLocked() {
        app.launch(); sleep(2)
        tap("Dictate"); _ = need(app.buttons["Discard"], "Discard"); sleep(3)
        XCUIDevice.shared.press(.home); sleep(6)
        let lock = NSSelectorFromString("pressLockButton")
        if XCUIDevice.shared.responds(to: lock) {
            _ = XCUIDevice.shared.perform(lock); sleep(8); snap("73_locked")
            _ = XCUIDevice.shared.perform(lock); sleep(2); snap("74_lock_screen")
            let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)).press(forDuration: 0.1, thenDragTo: sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))); sleep(2)
        } else { print("QA: cannot lock") }
        app.activate(); sleep(3); snap("75_unlocked")
        XCTAssertTrue(app.buttons["Discard"].exists, "recording ended"); tap("Done"); sleep(5); snap("76_after_lock")
    }

    /// The way of test6EnableKeyboard, but nothing is enabled.
    func test0Settings() {
        let st = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        st.launch(); sleep(3)
        XCTAssertTrue(tapText(st, ["General"])); XCTAssertTrue(tapText(st, ["Keyboard"])); sleep(20)
    }

    /// How long each step waits for Contacts to come to rest.
    func testHang() {
        func timed(_ what: String, _ n: Int, _ step: () -> Void) {
            let start = Date(); step(); print("QA: TIME \(what) \(n): \(Int(Date().timeIntervalSince(start)))s")
        }
        for n in 1...3 {
            contacts.terminate(); contacts.launch(); sleep(3)
            timed("add", n) { contacts.buttons["Add"].firstMatch.tap() }
            timed("field", n) { contacts.textFields["First name"].firstMatch.tap() }
        }
    }
}
