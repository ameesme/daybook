import XCTest

// The iCloud way in. Skipped unless CLOUD_SHOTS is set, because it needs a phone that is not paired: see uicloud.sh.
final class CloudFlowTests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        guard let shots = ProcessInfo.processInfo.environment["CLOUD_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/" + name + ".png"))
    }

    override func setUpWithError() throws {
        try XCTSkipIf((ProcessInfo.processInfo.environment["CLOUD_SHOTS"] ?? "").isEmpty)
    }

    private func pickICloud() {
        app.launch()
        XCTAssertTrue(app.buttons["get started"].waitForExistence(timeout: 15))
        app.buttons["get started"].tap()
        XCTAssertTrue(app.buttons["continue with iCloud"].waitForExistence(timeout: 5))
        sleep(1)
        shot("1-cards")
        app.buttons["continue with iCloud"].tap()
    }

    func testAWithoutAnAccount() {
        pickICloud()
        XCTAssertTrue(app.buttons["try again"].waitForExistence(timeout: 20))
        sleep(1)
        shot("2-signed-out")
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["continue with self hosted"].waitForExistence(timeout: 5))
        sleep(1)
        app.swipeRight()
        XCTAssertTrue(app.buttons["get started"].waitForExistence(timeout: 5), "dragging goes back a screen")
        sleep(1)
        app.buttons["get started"].tap()
        XCTAssertTrue(app.buttons["continue with iCloud"].waitForExistence(timeout: 5), "and the way on is still there")
    }

    func testBTheWholeWay() {
        app.launchEnvironment["DAYBOOK_CLOUD"] = "memory"
        pickICloud()
        XCTAssertTrue(app.buttons["open today"].waitForExistence(timeout: 10))
        sleep(1)
        shot("3-ready")
        app.buttons["open today"].tap()
        let note = app.textViews.firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        note.typeText("- written with iCloud")
        app.buttons["hide keyboard"].tap()
        XCTAssertTrue(app.staticTexts["saving"].waitForNonExistence(timeout: 10))
        shot("4-today")
        app.buttons["find"].firstMatch.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        app.textFields.firstMatch.typeText("settings\n")
        XCTAssertTrue(app.staticTexts["iCloud"].waitForExistence(timeout: 5))
        sleep(2)
        shot("5-settings")
        XCTAssertTrue(app.staticTexts["online"].exists)
        XCTAssertFalse(app.staticTexts["devices"].exists)
        app.buttons["stop"].tap()
        XCTAssertTrue(app.buttons["stop syncing"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot("6-stop")
        app.buttons["stop syncing"].firstMatch.tap()
        XCTAssertTrue(app.buttons["get started"].waitForExistence(timeout: 10))
    }

    // Types on the keys themselves, because only those show and follow the shift the system sets.
    private func press(_ word: String) {
        for c in word {
            let key = app.keyboards.firstMatch.keys[String(c)]
            XCTAssertTrue(key.waitForExistence(timeout: 3), "\(c) of \(word)")
            key.tap()
        }
    }

    func testCCapitals() {
        app.launchEnvironment["DAYBOOK_CLOUD"] = "memory"
        pickICloud()
        XCTAssertTrue(app.buttons["open today"].waitForExistence(timeout: 10))
        sleep(1)
        app.buttons["open today"].tap()
        let note = app.textViews.firstMatch, keys = app.keyboards.firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        XCTAssertTrue(keys.waitForExistence(timeout: 10))
        sleep(1)
        // The test before this one leaves a list item in the note, and two returns end that list.
        if !(note.value as? String ?? "").isEmpty { note.typeText("\n\n") }
        for kind in ["to-do", "list", "plain"] {
            if kind != "plain" { app.buttons[kind].firstMatch.tap() }
            for word in ["Go", "Teh"] {
                press(word)
                keys.keys["space"].tap()
                press("us")
                keys.buttons["return"].tap()
            }
            press("No")
            keys.keys["delete"].tap()
            keys.keys["delete"].tap()
            press("No")
            keys.buttons["return"].tap()
            keys.buttons["return"].tap()
        }
        let text = note.value as? String ?? ""
        XCTAssertTrue(text.contains("- [ ] Go us\n- [ ] The us\n- [ ] No\n- Go us\n- The us\n- No\nGo us\nThe us\nNo"), text)
    }

    // Goes on with the notes of the test before this one.
    func testDReviewOnTheSecondDay() {
        app.launchEnvironment["DAYBOOK_CLOUD"] = "memory"
        app.launchArguments = ["-usedDays", "(\"2020-01-01\")"]
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15))
        let asks = NSPredicate(format: "label CONTAINS[c] 'enjoying'")
        let here = app.staticTexts.containing(asks).firstMatch, above = XCUIApplication(bundleIdentifier: "com.apple.springboard").staticTexts.containing(asks).firstMatch
        XCTAssertFalse(here.exists || above.exists, "not right at the start")
        for _ in 0..<20 where !here.exists && !above.exists { sleep(1) }
        shot("7-review")
        XCTAssertTrue(here.exists || above.exists)
    }
}
