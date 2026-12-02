import XCTest

/// Weekly Review on iPhone (#240): add an area with a budget from Lists,
/// open the review from Lists, and see the area's row. Runs with
/// `-uiTesting`.
final class WeeklyReviewUITests: XCTestCase {
    @MainActor
    func testOpenTheReviewFromLists() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        createVault(app)

        app.tabBars.buttons["Lists"].tap()
        app.buttons["newArea"].firstMatch.tap()
        let name = app.textFields["areaName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Work")
        let budget = app.textFields["areaBudgetInput"]
        budget.tap()
        budget.typeText("10h")
        app.buttons["saveArea"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["area-Work"].waitForExistence(timeout: 5))

        app.buttons["list-Weekly Review"].tap()
        let row = app.descendants(matching: .any)["review-Work"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("10h budget"), row.label)
        XCTAssertTrue(row.label.contains("Nothing planned"), row.label)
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
