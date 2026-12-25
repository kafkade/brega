import XCTest

/// Accessibility baseline (N-08, #244): Apple's automated audit on every
/// main screen on iPhone, with some data so lists and rows are populated.
/// Runs with `-uiTesting`. The audit's verdicts vary from run to run, so CI
/// runs these nightly and by hand, never to decide on a pull request, and
/// counts only what two attempts report (docs/ci-jobs.md).
final class AccessibilityUITests: XCTestCase {
    private var auditTypes: XCUIAccessibilityAuditType = .all

    @MainActor
    func testEveryMainScreenPassesTheAccessibilityAudit() throws {
        try runAudit(textSize: nil)
    }

    /// The same at the largest accessibility text size (Dynamic Type).
    @MainActor
    func testEveryMainScreenPassesTheAuditAtTheLargestTextSize() throws {
        try runAudit(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    }

    /// At the default size, Dynamic Type and clipping are left to the
    /// large-size run: there the screens are laid out at that size, while
    /// the audit's simulated scaling doesn't re-run layouts that stack
    /// content at large sizes.
    @MainActor
    private func runAudit(textSize: String?) throws {
        auditTypes = textSize == nil
            ? XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])
            : .all
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
            + (textSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        createVault(app)

        // Data: an area with a budget, a task in it planned for today, a habit.
        app.tabBars.buttons["Lists"].tap()
        app.buttons["newArea"].firstMatch.tap()
        XCTAssertTrue(app.textFields["areaName"].waitForExistence(timeout: 5))
        app.textFields["areaName"].typeText("Work")
        app.buttons["saveArea"].tap()
        app.tabBars.buttons["Today"].tap()
        app.buttons["newTask"].firstMatch.tap()
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 5))
        app.textFields["taskTitle"].typeText("Write report")
        app.buttons["saveTask"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["task-Write report"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Habits"].tap()
        app.buttons["newHabit"].firstMatch.tap()
        XCTAssertTrue(app.textFields["habitTitle"].waitForExistence(timeout: 5))
        app.textFields["habitTitle"].typeText("Read")
        app.buttons["saveHabit"].tap()
        XCTAssertTrue(app.buttons["habitToggle"].waitForExistence(timeout: 5))

        audit(app, "Habits")
        app.buttons["habitToggle"].tap()
        app.staticTexts["Read"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detailStreak"].waitForExistence(timeout: 5))
        settle()
        audit(app, "Habit details")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["Today"].tap()
        audit(app, "Today")
        app.descendants(matching: .any)["task-Write report"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["detailTitle"].waitForExistence(timeout: 5))
        settle()
        audit(app, "Task details")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["Inbox"].tap()
        audit(app, "Inbox")

        app.tabBars.buttons["Lists"].tap()
        audit(app, "Lists")
        app.buttons["list-Weekly Review"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["review-Work"].waitForExistence(timeout: 5))
        settle()
        audit(app, "Weekly Review")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["Timer"].tap()
        audit(app, "Timer")
        app.buttons["Focus"].tap()
        audit(app, "Focus")
        app.buttons["startFocus"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focusCountdown"].waitForExistence(timeout: 5))
        audit(app, "Focus running")
        app.buttons["stopFocus"].tap()

        app.tabBars.buttons["Today"].tap()
        app.navigationBars.buttons["Settings"].tap()
        audit(app, "Settings")
    }

    /// Reported as clipped at the largest text size but fully visible and
    /// wrapping (checked on screenshots): system `Label`s with an icon.
    private static let notClipped: Set<String> = [
        "Lists/Logbook", "Lists/Work", "Weekly Review/Nothing planned",
    ]

    /// Height of the blurred edge iOS 26 draws above the tab bar.
    private static let tabBarEdge: CGFloat = 44

    /// Let navigation animations finish so the audit sees a settled screen.
    private func settle() {
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Run the audit on the current screen; each issue is a failure naming
    /// the screen and the element.
    ///
    /// Not failures: contrast that "nearly passed" (the system's own
    /// secondary text styles), contrast of disabled controls (exempt under
    /// WCAG 1.4.3), and contrast of content under or just above the
    /// translucent tab bar. iOS 26's audit measures that against the bar's
    /// blurred edge rather than the content's own background: a footer
    /// 19 pt above the bar, rendered at 5.4:1, was flagged; scrolled away,
    /// it passed.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) {
        settle()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = screen
        shot.lifetime = .keepAlways
        add(shot)
        do {
            try app.performAccessibilityAudit(for: auditTypes) { issue in
                if issue.auditType == .contrast {
                    if issue.compactDescription.contains("nearly passed") { return true }
                    if let element = issue.element {
                        if !element.isEnabled { return true }
                        let bar = app.tabBars.firstMatch
                        if bar.exists {
                            let edge = Self.tabBarEdge
                            let zone = CGRect(x: bar.frame.minX, y: bar.frame.minY - edge,
                                              width: bar.frame.width, height: bar.frame.height + edge)
                            if element.frame.intersects(zone) { return true }
                        }
                    }
                }
                if issue.auditType == .textClipped, let element = issue.element,
                   Self.notClipped.contains("\(screen)/\(element.label)") {
                    return true
                }
                // A SwiftUI node with no element can't be located; in review
                // these were rows scrolled under the tab bar. Kept as notes.
                if issue.element == nil, [.contrast, .textClipped].contains(issue.auditType) {
                    XCTContext.runActivity(named: "Note — \(screen): \(issue.compactDescription)") { _ in }
                    return true
                }
                let element = issue.element.map {
                    "\($0.elementType.rawValue) '\($0.label)' [\($0.identifier)] at \($0.frame)"
                } ?? issue.detailedDescription
                let finding = "\(screen): \(issue.compactDescription) — \(element)"
                // For .github/scripts/run-audits.py.
                print("AUDIT FINDING: \(finding.replacingOccurrences(of: "\n", with: " "))")
                XCTFail(finding)
                return true
            }
        } catch {
            XCTFail("\(screen): audit failed to run: \(error)")
        }
    }

    /// Onboard: create the vault and confirm its recovery code.
    @MainActor
    private func createVault(_ app: XCUIApplication) {
        app.buttons["createVault"].tap()
        let codeLabel = app.staticTexts["recoveryCode"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 10))
        audit(app, "Recovery code")
        let code = codeLabel.label == "Recovery code" ? (codeLabel.value as? String ?? "") : codeLabel.label
        let lastGroup = String(code.replacingOccurrences(of: " ", with: "").split(separator: "-").last ?? "")
        let field = app.textFields["recoveryConfirmInput"]
        // Right after the audit, a tap can land before the field accepts
        // focus (seen on CI); type only once it has it.
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        field.tap()
        if XCTWaiter.wait(for: [focused], timeout: 3) != .completed {
            field.tap()
        }
        field.typeText(lastGroup)
        app.buttons["confirmRecoveryCode"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mainContent"].waitForExistence(timeout: 10))
    }
}
