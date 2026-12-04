import XCTest

/// Habits on iPhone (#239): add a daily habit, check it off for today (the
/// streak shows 1), and undo it. Runs with `-uiTesting`.
final class HabitsUITests: XCTestCase {
    @MainActor
    func testAddCheckOffAndUndoAHabit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        createVault(app)

        app.tabBars.buttons["Habits"].tap()
        app.buttons["newHabit"].firstMatch.tap()
        let title = app.textFields["habitTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText("Read 10 pages")
        app.buttons["saveHabit"].tap()

        let toggle = app.buttons["habitToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // The toggle names its habit, so it reads on its own (e.g. in the
        // VoiceOver rotor); the state is its value.
        XCTAssertEqual(toggle.label, "Read 10 pages")
        XCTAssertEqual(toggle.value as? String, "Not done today")
        toggle.tap()
        XCTAssertTrue(waitForValue(toggle, "Done today"))
        XCTAssertTrue(app.staticTexts["Current streak: 1 days"].exists || app.descendants(matching: .any)["Current streak: 1 days"].exists)

        toggle.tap()
        XCTAssertTrue(waitForValue(toggle, "Not done today"), "tapping again undoes today")
    }

    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    /// Onboard: create the vault and confirm its recovery code.
    @MainActor
    private func createVault(_ app: XCUIApplication) {
        app.buttons["createVault"].tap()
        let codeLabel = app.staticTexts["recoveryCode"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 10))
        let code = codeLabel.label == "Recovery code" ? (codeLabel.value as? String ?? "") : codeLabel.label
        let lastGroup = String(code.replacingOccurrences(of: " ", with: "").split(separator: "-").last ?? "")
        let field = app.textFields["recoveryConfirmInput"]
        field.tap()
        field.typeText(lastGroup)
        app.buttons["confirmRecoveryCode"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mainContent"].waitForExistence(timeout: 10))
    }
}
