import XCTest

/// Settings shows sync status (spec 001 FR-010). Runs with `-uiTesting
/// -uiTestingICloud`: a fresh vault and an empty in-memory iCloud zone.
final class SyncSettingsUITests: XCTestCase {
    @MainActor
    func testSettingsShowsWhenTheVaultLastSynced() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingICloud"]
        app.launch()

        // iCloud is checked first; it holds no vault, so creating is offered.
        let create = app.buttons["createVault"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertTrue(create.waitForEnabled(timeout: 10))
        create.tap()
        let codeLabel = app.staticTexts["recoveryCode"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 10))
        let code = codeLabel.label == "Recovery code" ? (codeLabel.value as? String ?? "") : codeLabel.label
        let lastGroup = String(code.replacingOccurrences(of: " ", with: "").split(separator: "-").last ?? "")
        let field = app.textFields["recoveryConfirmInput"]
        field.tap()
        field.typeText(lastGroup)
        app.buttons["confirmRecoveryCode"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mainContent"].waitForExistence(timeout: 10))

        app.navigationBars.buttons["Settings"].tap()
        let status = app.descendants(matching: .any)["syncStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let synced = NSPredicate(format: "label BEGINSWITH 'Sync: Last synced'")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: synced, object: status)], timeout: 10), .completed,
                       "status was \(status.label)")
        XCTAssertFalse(app.descendants(matching: .any)["iCloudRecoveryNotSetUp"].exists,
                       "a new vault uploads its recovery header")
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter.wait(for: [enabled], timeout: timeout) == .completed
    }
}
