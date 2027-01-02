import XCTest

/// Accessibility baseline (N-08, #244): Apple's automated audit on every
/// main screen on iPhone, with some data so lists and rows are populated.
/// Runs with `-uiTesting -uiTestingICloud` (an empty in-memory iCloud zone),
/// so onboarding checks iCloud and Settings shows sync, as with iCloud on.
/// The audit's verdicts vary from run to run, so CI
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
        app.launchArguments = ["-uiTesting", "-uiTestingICloud"]
            + (textSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        createVault(app)

        // Data: an area with a budget, a task in it planned for today, a habit.
        app.tabBars.buttons["Lists"].tap()
        app.buttons["newArea"].firstMatch.tap()
        XCTAssertTrue(app.textFields["areaName"].waitForExistence(timeout: 5))
        audit(app, "New area")
        type("Work", into: app.textFields["areaName"])
        app.buttons["saveArea"].tap()
        app.tabBars.buttons["Today"].tap()
        app.buttons["newTask"].firstMatch.tap()
        XCTAssertTrue(app.textFields["taskTitle"].waitForExistence(timeout: 5))
        audit(app, "New task")
        type("Write report", into: app.textFields["taskTitle"])
        app.buttons["saveTask"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["task-Write report"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Habits"].tap()
        app.buttons["newHabit"].firstMatch.tap()
        XCTAssertTrue(app.textFields["habitTitle"].waitForExistence(timeout: 5))
        audit(app, "New habit")
        type("Read", into: app.textFields["habitTitle"])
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
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        audit(app, "Settings")
        reveal(app.descendants(matching: .any)["syncStatus"], in: app)
        audit(app, "Settings, sync and backup")

        app.swipeDown()
        reveal(app.buttons["Lock Vault"], in: app, swipingUp: false)
        app.buttons["Lock Vault"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        audit(app, "Unlock")
        app.terminate()

        // A library that can't be opened, and one waiting for its key
        // (spec 003), each started directly.
        for (argument, screen) in [("damaged", "Refused"), ("earlierBuild", "Earlier build"), ("waiting", "Waiting for key")] {
            app.launchArguments = ["-uiTesting", "-uiTestingRefusal", argument]
                + (textSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
            app.launch()
            XCTAssertTrue(app.buttons["tryAgain"].waitForExistence(timeout: 10))
            audit(app, screen)
            if argument == "waiting" {
                app.buttons["eraseLibrary"].tap()
                XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
                audit(app, "Erase confirmation")
                app.alerts.firstMatch.buttons["Cancel"].firstMatch.tap()
            }
            app.terminate()
        }
    }

    /// Reported as clipped at the largest text size but fully visible and
    /// wrapping (checked on screenshots): system `Label`s with an icon, and
    /// the area name field's placeholder ("e.g. Work, Home, Health"). Keyed
    /// by label, or by identifier for an element without one.
    private static let notClipped: Set<String> = [
        "Lists/Logbook", "Lists/Work", "Weekly Review/Nothing planned", "New area/areaName",
    ]

    /// Height of the blurred edge iOS 26 draws above the tab bar (and below
    /// the navigation bar).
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
                        // Content behind the keyboard is measured against
                        // its blur, like content under the tab bar.
                        let keyboard = app.keyboards.firstMatch
                        if keyboard.exists, element.frame.intersects(keyboard.frame) { return true }
                        let bar = app.tabBars.firstMatch
                        if bar.exists {
                            let edge = Self.tabBarEdge
                            let zone = CGRect(x: bar.frame.minX, y: bar.frame.minY - edge,
                                              width: bar.frame.width, height: bar.frame.height + edge)
                            if element.frame.intersects(zone) { return true }
                        }
                        // The same at the top: rows scrolled under the
                        // translucent navigation bar and its blurred edge.
                        let top = app.navigationBars.firstMatch
                        if top.exists, element.frame.minY < top.frame.maxY + Self.tabBarEdge { return true }
                    }
                }
                // Toolbar buttons (Cancel, Add) are system bar items: iOS
                // caps their size, and long-pressing one shows it enlarged
                // (Large Content Viewer).
                if issue.auditType == .dynamicType, let element = issue.element,
                   app.navigationBars.allElementsBoundByIndex.contains(where: { $0.frame.contains(element.frame) }) {
                    return true
                }
                // A confirmation is the system's alert: iOS lays out and sizes
                // its text, not the app. Some of its parts come with no element.
                if issue.auditType == .dynamicType, app.alerts.firstMatch.exists,
                   issue.element.map({ element in
                       app.alerts.allElementsBoundByIndex.contains { $0.frame.contains(element.frame) }
                   }) ?? true {
                    return true
                }
                if issue.auditType == .textClipped, let element = issue.element,
                   Self.notClipped.contains("\(screen)/\(element.label.isEmpty ? element.identifier : element.label)") {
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

    /// Onboard: the welcome screen and what the recovery code opens, then
    /// create the vault and confirm its recovery code.
    @MainActor
    private func createVault(_ app: XCUIApplication) {
        let create = app.buttons["createVault"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: create)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "iCloud was checked")
        audit(app, "Welcome")
        app.buttons["showRecover"].tap()
        XCTAssertTrue(app.staticTexts["recoveryCodeExplained"].waitForExistence(timeout: 5))
        audit(app, "What the recovery code opens")
        app.buttons["Back"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        let codeLabel = app.staticTexts["recoveryCode"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 10))
        audit(app, "Recovery code")
        let code = codeLabel.label == "Recovery code" ? (codeLabel.value as? String ?? "") : codeLabel.label
        let lastGroup = String(code.replacingOccurrences(of: " ", with: "").split(separator: "-").last ?? "")
        type(lastGroup, into: app.textFields["recoveryConfirmInput"])
        app.buttons["confirmRecoveryCode"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mainContent"].waitForExistence(timeout: 10))
    }

    /// Scroll in short steps until `element` is on screen and clear of the
    /// tab bar's blurred edge: long lists load their rows lazily, so at large
    /// text sizes a row below the fold doesn't exist yet.
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, swipingUp: Bool = true) {
        func clear() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let bar = app.tabBars.firstMatch
            return !bar.exists || element.frame.maxY <= bar.frame.minY - Self.tabBarEdge
        }
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        for _ in 0..<20 where !clear() {
            if swipingUp {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            } else {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            }
        }
        XCTAssertTrue(clear(), "\(element) is on screen")
    }

    /// Type into a field. Right after an audit, a tap can land before the
    /// field accepts focus (seen on CI); type only once it has it.
    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        if !((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) {
            field.tap()
            if XCTWaiter.wait(for: [focused], timeout: 3) != .completed {
                field.tap()
            }
        }
        field.typeText(text)
    }
}
