import XCTest

final class FlowTests: XCTestCase {
    private let app = XCUIApplication()
    private var shots: String { ProcessInfo.processInfo.environment["SHOTS"] ?? NSTemporaryDirectory() }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/" + name + ".png"))
    }

    private func pickSelfHosted() {
        let own = app.buttons["continue with self hosted"]
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        own.tap()
    }

    override func setUp() {
        continueAfterFailure = true
    }

    func testAPairingThroughTheWayIn() {
        let spec = (ProcessInfo.processInfo.environment["DAYBOOK_PAIR"] ?? "").split(separator: " ").map(String.init)
        guard spec.count == 3 else { return XCTFail("run through uitest.sh") }
        if !(ProcessInfo.processInfo.environment["DAYBOOK_LOOK"] ?? "").isEmpty {
            app.launch()
            XCTAssertTrue(app.buttons["get started"].waitForExistence(timeout: 15))
            app.buttons["get started"].tap()
            pickSelfHosted()
            usleep(700_000)
            shot("0a1-looking")
            for i in 0..<24 {
                if app.staticTexts.containing(NSPredicate(format: "label CONTAINS ':8750'")).firstMatch.exists {
                    shot("0a2-found")
                    break
                }
                if app.textFields.firstMatch.exists { break }
                if i == 8 { shot("0a1-looking-later") }
                usleep(500_000)
            }
            app.terminate()
        }
        app.launchEnvironment["DAYBOOK_NO_LOOK"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["get started"].waitForExistence(timeout: 15))
        sleep(1)
        shot("0a-intro")
        app.swipeLeft()
        XCTAssertTrue(app.buttons["slide 2 of 3"].isSelected, "a swipe goes to the next slide")
        app.buttons["slide 3 of 3"].tap()
        sleep(8)
        XCTAssertTrue(app.buttons["slide 3 of 3"].isSelected, "the slides stay where someone put them")
        shot("0a3-host")
        app.buttons["get started"].tap()
        XCTAssertTrue(app.buttons["continue with iCloud"].waitForExistence(timeout: 5))
        sleep(1)
        shot("0a4-home")
        pickSelfHosted()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        sleep(1)
        field.typeText(spec[0].replacingOccurrences(of: "http://", with: ""))
        shot("0b-server")
        app.buttons["connect"].tap()
        XCTAssertTrue(app.staticTexts["code please"].waitForExistence(timeout: 8))
        sleep(1)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2))
        edge.press(forDuration: 0.05, thenDragTo: edge.withOffset(CGVector(dx: 90, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.staticTexts["code please"].waitForExistence(timeout: 3), "let go early, it stays")
        app.swipeRight()
        XCTAssertTrue(app.staticTexts["server please"].waitForExistence(timeout: 3), "dragging goes back a screen")
        sleep(1)
        shot("0b2-dragged-back")
        app.buttons["connect"].tap()
        XCTAssertTrue(app.staticTexts["code please"].waitForExistence(timeout: 8))
        sleep(1)
        app.textFields.firstMatch.typeText("aaaa-aaaa")
        shot("0c-code")
        app.textFields.firstMatch.typeText("\n")
        XCTAssertTrue(app.staticTexts["name this device"].waitForExistence(timeout: 5))
        sleep(1)
        app.textFields.firstMatch.typeText(" Test")
        // Typing makes the simulator's keyboard drop and come back, and the button moves along with it.
        sleep(2)
        shot("0d-name")
        app.buttons["pair"].tap()
        XCTAssertTrue(app.staticTexts["code please"].waitForExistence(timeout: 8), "a wrong code leads back to the code")
        sleep(1)
        shot("0e-wrong-code")
        app.textFields.firstMatch.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + spec[1].lowercased() + "\n")
        XCTAssertTrue(app.buttons["pair"].waitForExistence(timeout: 5))
        sleep(1)
        app.buttons["pair"].tap()
        XCTAssertTrue(app.buttons["open today"].waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "nothing left to type")
        shot("0f-ready")
        app.buttons["open today"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 10))
    }

    func testWritingAndGettingAround() {
        app.launch()
        let note = app.textViews.element(boundBy: 0)
        XCTAssertTrue(note.waitForExistence(timeout: 15))
        sleep(2)
        shot("1-day")

        note.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 9, dy: 80)).tap()
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "ticking a box must not start typing")
        XCTAssertTrue((note.value as? String ?? "").contains("- [x] call mum"))
        shot("2-ticked")

        let corner = note.coordinate(withNormalizedOffset: .zero)
        corner.withOffset(CGVector(dx: 120, dy: 131)).press(forDuration: 0.7, thenDragTo: corner.withOffset(CGVector(dx: 120, dy: 76)), withVelocity: .slow, thenHoldForDuration: 0.4)
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "moving a line must not start typing")
        XCTAssertTrue((note.value as? String ?? "").contains("- a bullet\n- [x] call mum\n- [x] buy film"), note.value as? String ?? "")
        shot("2b-moved")

        note.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 1)).withOffset(CGVector(dx: 0, dy: -8)).tap()
        sleep(1)
        note.typeText("\n- [ ] from the phone\nand a second one\n\nplain **bold** words")
        sleep(1)
        shot("3-typing")
        let text = note.value as? String ?? ""
        XCTAssertTrue(text.contains("- [ ] from the phone\n- [ ] and a second one\nplain **bold** words"), text)
        app.buttons["undo"].tap()
        app.buttons["redo"].tap()
        sleep(1)
        shot("3b-after-undo-redo")
        XCTAssertEqual(note.value as? String ?? "", text)
        note.typeText("\n- [ ] boxed")
        sleep(1)
        XCTAssertTrue(app.buttons["to-do"].isSelected, "the bar shows what holds at the cursor")
        XCTAssertFalse(app.buttons["bold"].isSelected)
        shot("3c-focused")
        if app.windows.firstMatch.frame.width <= 820 {
            let high = note.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 30))
            high.press(forDuration: 0.05, thenDragTo: high.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(2)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "pulling the note down puts the keyboard away")
            XCTAssertFalse(app.buttons["hide keyboard"].exists, "and its bar with it")
            XCTAssertTrue(app.buttons["calendar"].isHittable)
            shot("3d-pulled")
            note.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 1)).withOffset(CGVector(dx: 0, dy: -8)).tap()
            sleep(1)
        }
        app.buttons["hide keyboard"].tap()
        sleep(2)
        shot("4-written")

        app.swipeUp()
        sleep(1)
        app.buttons["add a note to this day"].tap()
        sleep(1)
        let fresh = app.textViews.element(boundBy: app.textViews.count - 1)
        fresh.typeText("ideas\nfirst idea")
        sleep(1)
        shot("5-new-card")
        app.buttons["hide keyboard"].tap()
        sleep(1)

        let cards = app.textViews.count, bins = app.buttons.matching(identifier: "delete")
        bins.element(boundBy: bins.count - 1).tap()
        XCTAssertTrue(app.buttons["undo delete"].waitForExistence(timeout: 3), "a delete can be taken back")
        XCTAssertEqual(app.textViews.count, cards - 1)
        shot("5b-deleted")
        app.buttons["undo delete"].tap()
        sleep(1)
        XCTAssertEqual(app.textViews.count, cards, "undo brings the note back")
        bins.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["undo delete"].waitForExistence(timeout: 3))
        sleep(7)
        XCTAssertFalse(app.buttons["undo delete"].exists, "the toast leaves by itself")
        XCTAssertEqual(app.textViews.count, cards - 1)

        app.buttons["calendar"].tap()
        sleep(1)
        shot("6-calendar")
        if !app.staticTexts["we"].firstMatch.waitForExistence(timeout: 2) { app.buttons["calendar"].tap() }
        let column = app.staticTexts["we"].firstMatch.frame.midX
        let height = app.windows.firstMatch.frame.height
        for _ in 0..<30 where !app.staticTexts["june 2025"].exists {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: column, dy: height * 0.7))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: column, dy: height * 0.2)))
        }
        XCTAssertTrue(app.staticTexts["june 2025"].exists, "the calendar keeps going back as it is scrolled")
        shot("6b-calendar-scrolled")
        app.buttons["book"].tap()
        sleep(1)
        shot("7-book")
        app.buttons["kickstarter"].firstMatch.tap()
        sleep(1)
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").contains("notes about the campaign"))
        shot("7b-note")
        app.buttons["find"].tap()
        sleep(1)
        app.textFields.firstMatch.typeText("idea")
        sleep(2)
        shot("8-find")
        XCTAssertTrue(app.staticTexts["first idea"].exists, app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))
        app.textFields.firstMatch.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "sett")
        sleep(1)
        XCTAssertTrue(app.staticTexts["settings"].exists)
        app.textFields.firstMatch.typeText("\n")
        sleep(2)
        XCTAssertTrue(app.staticTexts["statistics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'this one'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pair a device"].exists)
        XCTAssertTrue(app.buttons["change"].exists, "the server's address can be changed")
        shot("9-settings")
        app.buttons["today"].tap()
        sleep(1)
        let width = app.windows.firstMatch.frame.width
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width * 0.5, dy: height * 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: width * 0.25, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(1)
        XCTAssertTrue(app.staticTexts["today"].exists, "a look at the day before, let go early, comes back to today")
        app.swipeRight()
        sleep(1)
        XCTAssertTrue(app.staticTexts["yesterday"].exists, "a swipe goes to the day before")
        shot("10-yesterday")
        app.swipeLeft()
        sleep(1)
        XCTAssertTrue(app.staticTexts["today"].exists, "and back")
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").contains("from the phone"), "with the note as it was")
    }

    func testXDaysStayPutSideways() {
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
        app.buttons["today"].firstMatch.tap()
        var shownDay = ""
        func left() -> CGFloat {
            let all = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\u{b7} week")).allElementsBoundByIndex
            let shown = all.filter { app.windows.firstMatch.frame.contains($0.frame) }
            XCTAssertEqual(shown.count, 1, "one day in view: \(all)")
            shownDay = shown.first?.label ?? ""
            return shown.first?.frame.minX ?? -1
        }
        sleep(1)
        let upright = left()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        let first = left()
        shot("13-sideways")
        for n in 1...3 {
            app.swipeRight()
            sleep(1)
            XCTAssertEqual(left(), first, accuracy: 1, "day \(n) back")
        }
        shot("13b-sideways-swiped")
        XCUIDevice.shared.orientation = .landscapeRight
        sleep(2)
        shot("13c-other-side")
        app.swipeLeft()
        sleep(1)
        XCTAssertEqual(left(), first, accuracy: 1, "the other way round")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertEqual(left(), upright, accuracy: 1, "upright again")
        let day = shownDay
        for way in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = way
            sleep(2)
            _ = left()
            XCTAssertEqual(shownDay, day, "turning the phone keeps the day")
        }
        shot("13d-upright")
    }

    func testXCodeBlocks() {
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
        if !app.buttons["kickstarter"].firstMatch.exists { app.buttons["book"].tap() }
        sleep(1)
        app.buttons["kickstarter"].firstMatch.tap()
        sleep(1)
        let note = app.textViews.firstMatch, code = app.buttons["code"]
        func text() -> String { note.value as? String ?? "" }
        note.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 1)).withOffset(CGVector(dx: 0, dy: -8)).tap()
        sleep(1)
        for (key, word) in [(" ", "space"), ("\n", "enter"), ("\t", "tab")] {
            note.typeText("\n```" + key + word)
            XCTAssertTrue(text().hasSuffix("\n```\n\(word)\n```"), text())
            if key == " " { shot("12-code") }
            guard code.exists else { continue }
            XCTAssertTrue(code.isSelected)
            code.tap()
            XCTAssertTrue(text().hasSuffix("\n" + word), text())
            XCTAssertFalse(code.isSelected)
        }
    }

    func testXAnotherFingerScrolls() {
        app.launch()
        XCTAssertTrue(app.buttons["book"].waitForExistence(timeout: 15))
        if !app.buttons["kickstarter"].firstMatch.exists { app.buttons["book"].tap() }
        let row = app.buttons["zz 5"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        sleep(1)
        let width = app.frame.width, height = app.frame.height, folder = app.buttons["trips"].firstMatch, inside = app.buttons["ferry times"].firstMatch
        // XCTest lifts a second finger once as it lands, so one that then slides sideways makes a single tap.
        for open in [true, false] {
            let at = row.frame, tap = CGPoint(x: folder.frame.minX + 60, y: folder.frame.midY)
            fingers([.rest(at: CGPoint(x: at.minX + 60, y: at.midY), for: 2.5), .drag(from: tap, to: CGPoint(x: tap.x + 80, y: tap.y), at: 1.3, taking: 0.3)])
            sleep(1)
            XCTAssertEqual(inside.exists, open, "a tap with another finger opens and closes a folder")
            XCTAssertEqual(row.frame.minX, at.minX, "and the held note stays where it was")
        }
        let was = row.frame
        let up = Finger.drag(from: CGPoint(x: width * 0.7, y: height * 0.75), to: CGPoint(x: width * 0.7, y: height * 0.5), at: 1.2, taking: 0.3)
        fingers([.rest(at: CGPoint(x: was.minX + 60, y: was.midY), for: 3.5), up])
        sleep(1)
        shot("8-book-scrolled")
        XCTAssertLessThan(row.frame.minY, was.minY - 100, "the book scrolls under a held note")
        app.swipeDown()
        app.swipeDown()
        app.buttons["series"].firstMatch.tap()
        sleep(1)
        let note = app.textViews.firstMatch
        let top = note.frame
        fingers([.rest(at: CGPoint(x: top.minX + 60, y: top.minY + 170), for: 3.5), up])
        sleep(1)
        shot("8b-note-scrolled")
        let lines = (note.value as? String ?? "").components(separatedBy: "\n").filter { $0.hasPrefix("- show") }
        XCTAssertGreaterThan(lines.firstIndex(of: "- show number 3") ?? 0, 7, "the note scrolls under a held item")
        XCTAssertEqual(lines.count, 40)
    }

    func testXLongNotesReachTheirEnd() {
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
        if !app.buttons["middling"].firstMatch.exists { app.buttons["book"].tap() }
        sleep(1)
        app.buttons["middling"].firstMatch.tap()
        sleep(1)
        let note = app.textViews.firstMatch, keys = app.keyboards.firstMatch, bar = app.buttons["hide keyboard"]
        note.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 1)).withOffset(CGVector(dx: 0, dy: -8)).tap()
        sleep(2)
        guard keys.exists, app.windows.firstMatch.frame.width <= 820 else { return }
        shot("11-middling-focused")
        XCTAssertLessThan(note.frame.maxY, bar.frame.minY, "tapping the last line of a note brings it up over the keyboard")
        XCTAssertFalse(app.buttons["indent more"].exists, "no indenting outside a list")
        note.typeText("\n- nested")
        XCTAssertTrue(app.buttons["indent more"].waitForExistence(timeout: 2))
        sleep(2)
        app.buttons["indent more"].tap()
        XCTAssertTrue((note.value as? String ?? "").hasSuffix("\n\t- nested"), note.value as? String ?? "")
        app.buttons["indent less"].tap()
        XCTAssertTrue((note.value as? String ?? "").hasSuffix("\n- nested"), note.value as? String ?? "")
        shot("11b-indent")
        bar.tap()
        sleep(1)
        app.buttons["book"].tap()
        sleep(1)
        app.buttons["series"].firstMatch.tap()
        sleep(1)
        note.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 200, dy: 300)).tap()
        sleep(2)
        let width = app.windows.firstMatch.frame.width
        for _ in 0..<8 {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 400))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 100)))
        }
        sleep(2)
        shot("11c-long-end")
        XCTAssertFalse(keys.exists, "dragging puts the keyboard away")
        XCTAssertLessThan(note.frame.maxY, app.buttons["find"].firstMatch.frame.minY, "and the end of a long note stays reachable")
    }

    func testYTypingAtTheEndOfALongNote() {
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
        guard app.windows.firstMatch.frame.width <= 820 else { return }
        if !app.buttons["longreal"].firstMatch.exists { app.buttons["book"].tap() }
        sleep(1)
        guard app.buttons["longreal"].firstMatch.exists else { return }
        app.buttons["longreal"].firstMatch.tap()
        sleep(1)
        let note = app.textViews.firstMatch, keys = app.keyboards.firstMatch
        let width = app.windows.firstMatch.frame.width
        func up() {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 400))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 100)))
        }
        for _ in 0..<16 { up() }
        sleep(1)
        shot("12-end-unfocused")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 330, dy: 597)).tap()
        sleep(2)
        shot("12b-end-focused")
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 380))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 180)), withVelocity: .slow, thenHoldForDuration: 1.5)
        shot("12c-end-held")
        sleep(2)
        shot("12d-end-released")
        XCTAssertFalse(keys.exists, "dragging puts the keyboard away")
        XCTAssertLessThan(note.frame.maxY, app.buttons["find"].firstMatch.frame.minY, "and the end of a long note stays reachable")
    }

    func testZUndoGoesOnThroughSavedVersions() {
        app.launch()
        let note = app.textViews.element(boundBy: 0)
        XCTAssertTrue(note.waitForExistence(timeout: 15))
        sleep(3)
        let latest = note.value as? String ?? ""
        XCTAssertTrue(latest.contains("plain **bold** words"), latest)
        note.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 1)).withOffset(CGVector(dx: 0, dy: -8)).tap()
        sleep(1)
        app.buttons["undo"].tap()
        sleep(3)
        let older = note.value as? String ?? ""
        XCTAssertNotEqual(older, latest, "undo with nothing typed should step back to the version saved before")
        XCTAssertTrue(latest.hasPrefix(older.prefix(20)), older)
        shot("11-undone")
        app.buttons["redo"].tap()
        sleep(3)
        XCTAssertEqual(note.value as? String ?? "", latest)
        app.buttons["hide keyboard"].tap()
    }
}
