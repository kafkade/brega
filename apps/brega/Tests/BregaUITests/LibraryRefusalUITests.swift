import XCTest

/// A library that can't be opened (spec 003, User Stories 2 and 3): the
/// reason in plain words, nothing to erase yet, and Try Again looking again.
final class LibraryRefusalUITests: XCTestCase {
    @MainActor
    func testARefusalExplainsItselfAndTryAgainLooksAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingRefusal", "wrongKey"]
        app.launch()

        let reason = app.staticTexts["refusalReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 10))
        XCTAssertEqual(reason.label, "This device's key doesn't open your library.")
        XCTAssertTrue(app.staticTexts["Your library and its key are kept."].exists)
        XCTAssertFalse(app.buttons["createVault"].exists, "nothing is created over it")

        // The launch-time refusal was simulated; looking again finds no library here.
        app.buttons["tryAgain"].tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testWaitingForTheKeySaysWhatTheRecoveryCodeOpens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingRefusal", "waiting"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["waitingForKey"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Your recovery code doesn't open this device's copy. It opens your vault from iCloud or from a backup."].exists)
        XCTAssertTrue(app.buttons["tryAgain"].exists)
    }
}
