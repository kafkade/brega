import XCTest

/// What VoiceOver reads (N-08, #244): the parts of the walkthrough in
/// docs/perf-a11y-baseline.md that the element tree can show, checked on
/// every pull request. Reading order, announcements, and the feel of it
/// stay a manual walkthrough on the owner's devices (#274). Habits' toggle
/// is checked in `HabitsUITests`. Runs with `-uiTesting`.
final class VoiceOverUITests: XCTestCase {
    @MainActor
    func testRowsButtonsAndValuesReadWhatTheyShow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        createVault(app)

        app.tabBars.buttons["Lists"].tap()
        app.buttons["newArea"].firstMatch.tap()
        let areaName = app.textFields["areaName"]
        XCTAssertTrue(areaName.waitForExistence(timeout: 5))
        areaName.typeText("Work")
        app.buttons["saveArea"].tap()
        app.tabBars.buttons["Today"].tap()

        // Planned for today (opened from Today), due today, with an
        // estimate, an area, and High priority.
        addTask(app, "Write report", priority: "High") {
            app.buttons["taskArea"].tap()
            app.buttons["Work"].firstMatch.tap()
            let due = app.switches["dueDate"]
            due.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertTrue(self.wait(due, value: "1"))
            let estimate = app.textFields["taskEstimate"]
            estimate.tap()
            XCTAssertTrue(self.wait(estimate, keyboardFocus: true))
            estimate.typeText("1h30m\n")
        }
        addTask(app, "Call Ana", priority: "Low")

        // Step 2: each row is one element reading its priority, title, and
        // details in the order shown. Low priority has no badge.
        let report = app.descendants(matching: .any)["task-Write report"].firstMatch
        XCTAssertEqual(report.label, "High priority, Write report, Today, Due Today, 1h30m, Work")
        XCTAssertEqual(app.descendants(matching: .any)["task-Call Ana"].firstMatch.label, "Call Ana, Today")

        // Step 3: the rotor lists buttons by label alone, so each complete
        // button names its task. Completing one moves it to the Logbook.
        XCTAssertEqual(app.buttons["complete-Write report"].label, "Complete Write report")
        XCTAssertEqual(app.buttons["complete-Call Ana"].label, "Complete Call Ana")
        app.buttons["complete-Call Ana"].tap()
        XCTAssertTrue(wait(app.descendants(matching: .any)["task-Call Ana"].firstMatch, exists: false))
        app.tabBars.buttons["Lists"].tap()
        app.buttons["list-Logbook"].tap()
        let reopen = app.buttons["complete-Call Ana"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        XCTAssertEqual(reopen.label, "Reopen Call Ana")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Today"].tap()

        // Step 4: details read each field with its value.
        report.tap()
        XCTAssertTrue(app.staticTexts["detailTitle"].waitForExistence(timeout: 5))
        for label in ["Area, Work", "Planned day, Today", "Due, Today", "Priority, High"] {
            XCTAssertTrue(app.staticTexts[label].exists, "details read \"\(label)\"")
        }
        XCTAssertEqual(app.staticTexts["detailEstimate"].label, "Estimate, 1h30m")
        XCTAssertEqual(app.staticTexts["detailTracked"].label, "Tracked, 0m")

        // Step 5: a timer started from the task. Its button says what it
        // will do; the running timer reads its title and elapsed time.
        let timer = app.buttons["detailTimer"]
        XCTAssertEqual(timer.label, "Start Timer")
        timer.tap()
        XCTAssertTrue(wait(timer, label: "Stop Timer"))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Timer"].tap()
        let running = app.descendants(matching: .any)["runningTimer"].firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 5))
        XCTAssertTrue(running.label.hasPrefix("Timer running, Write report, "), running.label)
        XCTAssertNotNil(running.label.range(of: #"Duration: \d+:\d\d$"#, options: .regularExpression), running.label)
        XCTAssertEqual(app.buttons["stopTimer"].label, "Stop")
        app.buttons["stopTimer"].tap()

        // Step 6: the countdown reads its phase, with the time left as its
        // value, and follows Pause and Resume.
        app.buttons["Focus"].tap()
        app.buttons["startFocus"].tap()
        let countdown = app.descendants(matching: .any)["focusCountdown"].firstMatch
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        XCTAssertEqual(countdown.label, "Working")
        let value = countdown.value as? String ?? ""
        XCTAssertNotNil(value.range(of: #"^\d+:\d\d left$"#, options: .regularExpression), value)
        app.buttons["pauseFocus"].tap()
        XCTAssertTrue(wait(countdown, label: "Paused"))
        app.buttons["resumeFocus"].tap()
        XCTAssertTrue(wait(countdown, label: "Working"))
        XCTAssertEqual(app.buttons["stopFocus"].label, "Stop")
        app.buttons["stopFocus"].tap()
    }

    /// Add a task from Today with a priority; `more` fills other fields.
    @MainActor
    private func addTask(_ app: XCUIApplication, _ title: String, priority: String, more: () -> Void = {}) {
        app.buttons["newTask"].tap()
        let field = app.textFields["taskTitle"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // Return hides the keyboard, which can cover the lower fields.
        field.typeText("\(title)\n")
        more()
        app.buttons["Priority, None"].tap()
        app.buttons[priority].firstMatch.tap()
        app.buttons["saveTask"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["task-\(title)"].waitForExistence(timeout: 5))
    }

    private func wait(_ element: XCUIElement, label: String) -> Bool {
        wait(element, NSPredicate(format: "label == %@", label))
    }

    private func wait(_ element: XCUIElement, value: String) -> Bool {
        wait(element, NSPredicate(format: "value == %@", value))
    }

    private func wait(_ element: XCUIElement, keyboardFocus: Bool) -> Bool {
        wait(element, NSPredicate(format: "hasKeyboardFocus == %@", NSNumber(value: keyboardFocus)))
    }

    private func wait(_ element: XCUIElement, exists: Bool) -> Bool {
        wait(element, NSPredicate(format: "exists == %@", NSNumber(value: exists)))
    }

    private func wait(_ element: XCUIElement, _ predicate: NSPredicate) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5) == .completed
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
