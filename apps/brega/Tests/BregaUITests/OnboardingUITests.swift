import XCTest

/// First-launch onboarding (#235): the recovery code is shown once and the
/// app opens only after the user confirms it. Runs with `-uiTesting` (fresh
/// vault location, in-memory key store).
final class OnboardingUITests: XCTestCase {
    @MainActor
    func testCreateVaultRequiresConfirmingTheRecoveryCode() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        app.buttons["createVault"].tap()

        let codeLabel = app.staticTexts["recoveryCode"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 10))
        let code = codeLabel.label == "Recovery code" ? (codeLabel.value as? String ?? "") : codeLabel.label
        let compact = code.replacingOccurrences(of: " ", with: "")
        let lastGroup = String(compact.split(separator: "-").last ?? "")
        XCTAssertEqual(lastGroup.count, 6, "code was \(code)")

        let field = app.textFields["recoveryConfirmInput"]
        field.tap()
        field.typeText("ZZZZZZ")
        app.buttons["confirmRecoveryCode"].tap()
        XCTAssertTrue(app.staticTexts["That doesn't match the last group of your code."]
            .waitForExistence(timeout: 5))
        XCTAssertTrue(codeLabel.exists, "still on the recovery code screen")

        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + lastGroup)
        app.buttons["confirmRecoveryCode"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["mainContent"].waitForExistence(timeout: 10))
        XCTAssertFalse(codeLabel.exists)
    }
}
