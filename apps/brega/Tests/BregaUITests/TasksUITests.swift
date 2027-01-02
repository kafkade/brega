import XCTest

/// Tasks on iPhone (#236): add a task planned for today with an estimate,
/// see it in Today, and complete it. Runs with `-uiTesting`.
final class TasksUITests: XCTestCase {
    @MainActor
    func testAddPlanAndCompleteATask() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        createVault(app)

        app.buttons["newTask"].tap()
        let title = app.textFields["taskTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // Return hides the keyboard. On the iPhone 17 Pro Max its suggestion
        // bar would cover the Estimate field, and a tap there hits the
        // keyboard (#286).
        title.typeText("Water plants\n")

        // Opened from Today, so it's already planned for today.
        let planned = app.switches["plannedDay"]
        XCTAssertTrue(planned.exists)
        XCTAssertEqual(planned.value as? String, "1")

        let estimate = app.textFields["taskEstimate"]
        type("soon", into: estimate)
        XCTAssertTrue(app.staticTexts["estimateError"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["saveTask"].isEnabled)

        estimate.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "1h30m")
        XCTAssertFalse(app.staticTexts["estimateError"].exists)
        app.buttons["saveTask"].tap()

        let row = app.descendants(matching: .any)["task-Water plants"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1h30m"].exists, "the row shows the estimate")

        app.buttons["complete-Water plants"].tap()
        XCTAssertTrue(waitForDisappearance(of: row))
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

    /// Type into a field once it has keyboard focus: a tap can land before
    /// the field accepts focus.
    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        func hasFocus() -> Bool { (field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
        for _ in 0..<3 where !hasFocus() {
            field.tap()
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            _ = XCTWaiter.wait(for: [focused], timeout: 2)
        }
        field.typeText(text)
    }

    private func waitForDisappearance(of element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: 5) == .completed
    }
}
