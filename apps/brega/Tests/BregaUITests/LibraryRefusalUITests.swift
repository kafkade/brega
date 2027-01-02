import XCTest

/// A library that can't be opened (spec 003, User Stories 2 and 3): the
/// reason in plain words, Try Again looking again, and an erase only after
/// confirming.
final class LibraryRefusalUITests: XCTestCase {
    @MainActor
    func testARefusalExplainsItselfAndTryAgainLooksAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingRefusal", "wrongKey"]
        app.launch()

        let reason = app.staticTexts["refusalReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 10))
        XCTAssertEqual(reason.label, "This device's key doesn't open your library.")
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
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Your recovery code doesn't open this device's copy")).firstMatch.exists)
        XCTAssertTrue(app.buttons["tryAgain"].exists)
    }

    @MainActor
    func testErasingNeedsConfirmationThenStartsOver() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingRefusal", "waiting"]
        app.launch()
        let erase = app.buttons["eraseLibrary"]
        XCTAssertTrue(erase.waitForExistence(timeout: 10))

        erase.tap()
        let alert = app.alerts["Erase this device's copy?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["waitingForKey"].waitForExistence(timeout: 5), "cancelling keeps it")

        erase.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Erase"].firstMatch.tap()
        XCTAssertTrue(app.buttons["createVault"].waitForExistence(timeout: 10), "then the welcome screen")
    }

    @MainActor
    func testABusyLibraryOffersNoErase() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingRefusal", "busy"]
        app.launch()
        XCTAssertTrue(app.buttons["tryAgain"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["eraseLibrary"].exists)
    }
}
