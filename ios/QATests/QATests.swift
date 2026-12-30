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
        sleep(1); snap("03_microphone"); tap("Allow microphone"); sleep(2); snap("04_anywhere"); tap("Done")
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
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        if need(search, "search") { search.tap(); search.typeText("two"); sleep(1); snap("25_search"); search.typeText("zzz"); sleep(1); snap("26_no_results")
            for l in ["Cancel", "Close", "close"] where app.buttons[l].exists { app.buttons[l].firstMatch.tap(); break } }
        sleep(1); tap("Settings"); sleep(1); snap("30_settings")
        tap("Languages"); sleep(1); snap("31_languages")
        tap("Add a language"); sleep(1); snap("32_add")
        let s2 = app.searchFields.firstMatch
        if need(s2, "language search") { s2.tap(); s2.typeText("ukr"); sleep(1); snap("33_add_search")
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ukrainian'")).firstMatch.tap(); sleep(2); snap("34_adding"); if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap(); sleep(2) } else { print("QA: downloaded before it could be cancelled") }; snap("35_cancelled") }
        for _ in 0..<3 where !app.buttons["Vocabulary"].exists { app.navigationBars.buttons.firstMatch.tap(); sleep(1) }
        tap("Vocabulary"); sleep(1); XCTAssertTrue(app.staticTexts["Łódź"].exists, "old vocabulary not imported"); snap("36_vocabulary")
        app.navigationBars.buttons.firstMatch.tap(); sleep(1); tap("Dictate in any app"); sleep(1); snap("37_anywhere")
        app.navigationBars.buttons.firstMatch.tap(); sleep(1); app.swipeUp(); sleep(1); snap("38_settings_bottom")
    }

    func test4ForeignURLDoesNotRecord() {
        app.launch(); sleep(2)
        XCUIDevice.shared.system.open(URL(string: "loquara://record/toggle")!); sleep(3)
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if sb.buttons["Open"].exists { sb.buttons["Open"].tap(); sleep(3) }
        XCTAssertFalse(app.buttons["Discard"].exists, "foreign URL started the microphone")
    }

    func test5ShortcutsIntent() {
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        app.terminate(); shortcuts.launch(); sleep(4)
        for label in ["Continue", "Get Started"] where shortcuts.buttons[label].exists { shortcuts.buttons[label].tap(); sleep(2) }
        snap("40_shortcuts")
        let lib = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Loquara'")).firstMatch
        if lib.waitForExistence(timeout: 5) { lib.tap(); sleep(3) }
        snap("41_shortcuts_loquara")
        shortcuts.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 270)).tap(); sleep(2); snap("41b_tapped"); print("QA: tapped at \(Date())")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for a in [shortcuts, springboard] { for l in ["Allow", "OK", "Continue"] where a.buttons[l].exists { print("QA: prompt \(l)"); a.buttons[l].tap() } }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "intent did not open the app"); snap("41c_after")
        XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 8), "intent did not start recording")
        snap("42_intent"); if app.buttons["Discard"].exists { app.buttons["Discard"].tap() }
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

    func own(_ l: String) -> XCUIElement? { contacts.buttons.matching(identifier: l).allElementsBoundByIndex.first { $0.frame.width > 100 } }

    func showKeyboard() -> Bool {
        contacts.terminate(); contacts.launch(); sleep(3)
        let add = contacts.buttons["Add"].firstMatch
        if add.waitForExistence(timeout: 5) { add.tap() }
        let field = contacts.textFields["First name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6)); field.tap(); sleep(2)
        let paste = contacts.buttons["Paste last note"].firstMatch
        let tutorial = contacts.descendants(matching: .any).matching(NSPredicate(format: "label == 'Continue'")).firstMatch
        for _ in 0..<6 where !paste.exists {
            if tutorial.exists { print("QA: tutorial"); tutorial.tap(); sleep(2) }
            for l in ["Next keyboard", "Next Keyboard", "Emoji"] where contacts.buttons[l].exists { contacts.buttons[l].firstMatch.tap(); break }
            sleep(2)
        }
        if !paste.exists { print("QA: \(contacts.debugDescription)"); snap("missing_keyboard"); XCTFail("keyboard not shown") }
        return paste.exists
    }

    func test7Diagnostics() {
        app.terminate()
        guard showKeyboard() else { return }
        print("QA: TREE \(contacts.debugDescription)")
        for n in 0..<5 {
            own("Dictate")?.tap(); sleep(7); snap("80_variant\(n)")
            contacts.buttons["Discard"].firstMatch.tap(); sleep(2)
        }
    }

    func test7KeyboardRecordsItself() {
        app.terminate()
        guard showKeyboard() else { return }
        snap("60_keyboard")
        let paste = contacts.buttons["Paste last note"].firstMatch
        paste.tap(); sleep(1); let pasted = value(); print("QA: pasted=\(pasted)"); XCTAssertGreaterThan(pasted.count, 5)
        contacts.buttons["Delete character"].firstMatch.press(forDuration: 6); sleep(1); print("QA: after backspace=\(value())"); snap("61_backspace")
        let language = contacts.buttons["Dictate in"].firstMatch
        if language.exists { print("QA: language=\(language.value ?? "")"); language.tap(); sleep(1); print("QA: language=\(language.value ?? "")"); snap("62_language") } else { XCTFail("no language key") }
        XCTAssertEqual(contacts.buttons.matching(identifier: "Dictate").count, 1, "system microphone key")

        own("Dictate")?.tap(); sleep(4); snap("63_keyboard_recording")
        XCTAssertEqual(contacts.state, .runningForeground, "the app was opened")
        XCTAssertNotNil(own("Done"), "the keyboard does not record")
        if contacts.buttons["Discard"].exists { contacts.buttons["Discard"].firstMatch.tap(); sleep(2); snap("64_discarded") }
        let before = value()
        own("Dictate")?.tap(); sleep(16); snap("65_keyboard_recording"); own("Done")?.tap(); sleep(6); snap("66_keyboard_result")
        let v = value(); print("QA: before=\(before) field=\(v)")
        XCTAssertTrue(v.count > before.count + 10, "text was not inserted: \(v)")
        XCTAssertLessThanOrEqual(v.components(separatedBy: "podróży").count, 3, "not exactly once: \(v)")
        // Leaving the screen while it records.
        own("Dictate")?.tap(); sleep(5); XCUIDevice.shared.press(.home); sleep(8)
        app.launch(); sleep(2); snap("67_notes_from_keyboard")
    }

    func test8KeyboardUsesTheApp() {
        app.terminate()
        guard showKeyboard() else { return }
        let before = value()
        own("Dictate")?.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "keyboard did not open the app")
        XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 8), "recording did not start"); sleep(8); snap("68_app_recording")
        contacts.activate(); sleep(4); snap("69_back_recording")
        let stop = own("Done")
        XCTAssertNotNil(stop); stop?.tap(); sleep(7); snap("69b_result")
        let v = value(); print("QA: before=\(before) field=\(v)")
        XCTAssertEqual(contacts.state, .runningForeground)
        XCTAssertTrue(v != before && v.count > 10, "text was not inserted: \(v)")
    }
}
