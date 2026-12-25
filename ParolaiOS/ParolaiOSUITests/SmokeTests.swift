import XCTest

/// Drives the main flows against the seeded library `UITestHarness` builds when `PAROLA_UITEST` is set.
@MainActor
final class SmokeTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["PAROLA_UITEST"] = "1"
        app.launch()
    }

    func testLibraryRenameDeleteAndRecover() throws {
        launch()
        let grocery = row("Grocery list")
        XCTAssertTrue(grocery.waitForExistence(timeout: 15))

        grocery.press(forDuration: 1)
        app.buttons["Rename…"].tap()
        let field = app.alerts.textFields.firstMatch
        field.clearAndType("Shopping list")
        app.alerts.buttons["Rename"].tap()
        let shopping = row("Shopping list")
        XCTAssertTrue(shopping.waitForExistence(timeout: 5))

        shopping.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(shopping.waitForNonExistence(timeout: 5))

        app.buttons["More"].tap()
        // iOS 27 adds the count under the title to the label.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recently Deleted")).firstMatch.tap()
        let deleted = app.staticTexts["Shopping list, 30 days left"]
        XCTAssertTrue(deleted.waitForExistence(timeout: 5))
        app.navigationBars["Recently Deleted"].buttons["Edit"].tap()
        deleted.tap()
        app.buttons["Recover"].tap()
        XCTAssertTrue(app.staticTexts["No Deleted Transcripts"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(row("Shopping list").waitForExistence(timeout: 5))
    }

    func testSearchFindsTranscriptText() throws {
        launch()
        XCTAssertTrue(row("Weekly sync").waitForExistence(timeout: 15))
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("printer")
        XCTAssertTrue(row("Grocery list").waitForNonExistence(timeout: 5))
        XCTAssertTrue(row("Weekly sync").exists)
    }

    func testTranscriptFindRenameAndSpeakers() throws {
        launch()
        let meeting = row("Weekly sync")
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        XCTAssertTrue(app.staticTexts["Weekly sync"].waitForExistence(timeout: 10))

        app.buttons["More"].tap()
        app.buttons["Find in Transcript"].tap()
        let find = app.textFields["Find in transcript"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.typeText("budget")
        XCTAssertTrue(app.staticTexts["1 of 2"].waitForExistence(timeout: 5))
        app.buttons["Next match"].tap()
        XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        app.buttons["More"].tap()
        app.buttons["Rename…"].tap()
        app.alerts.textFields.firstMatch.clearAndType("Team sync")
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(app.staticTexts["Team sync"].waitForExistence(timeout: 5))

        app.buttons["More"].tap()
        app.buttons["Speakers…"].tap()
        let anna = app.textFields["Name"].firstMatch
        XCTAssertTrue(anna.waitForExistence(timeout: 5))
        anna.clearAndType("Anna Rossi")
        app.buttons["Apply"].tap()
        XCTAssertTrue(app.staticTexts["Anna Rossi"].waitForExistence(timeout: 5))
    }

    func testPlayerBarPlaysAndPauses() throws {
        launch()
        let meeting = row("Weekly sync")
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        let position = app.sliders["Playback position"]
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "0:00 of 0:30"), object: position)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
    }

    func testRecordingTakeLandsInLibrary() throws {
        launch()
        XCTAssertTrue(row("Weekly sync").waitForExistence(timeout: 15))
        app.buttons["Record"].tap()
        XCTAssertTrue(app.staticTexts["Testing the recorder from the smoke test."].waitForExistence(timeout: 10))
        app.buttons["Mark this moment"].tap()
        app.buttons["Pause recording"].tap()
        XCTAssertTrue(app.buttons["Resume recording"].waitForExistence(timeout: 5))
        app.buttons["Resume recording"].tap()
        app.buttons["Stop and transcribe"].tap()
        XCTAssertTrue(row("Recording —").waitForExistence(timeout: 15))
    }

    private func row(_ title: String) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        tap()
        if let current = value as? String, !current.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
