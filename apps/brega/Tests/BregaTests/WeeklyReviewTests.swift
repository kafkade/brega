import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// The Weekly Review screen's data (#240, R-12) against the core function,
/// for a fixture vault built through the app client.
final class WeeklyReviewTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A vault with two areas, one archived area, and tasks covering every
    /// signal; returns the client and the workspace under it.
    private func fixture() async throws -> (client: BregaCoreClient, workspace: BregaWorkspace) {
        let path = dir.appendingPathComponent("r.bregavault").path
        let created = try await BregaWorkspace.createVault(path: path, deviceLabel: "test")
        let client = BregaCoreClient(workspace: created.workspace)
        let today = Day.today()

        let work = try await client.addArea(name: "Work", weeklyBudgetMinutes: 600)
        _ = try await client.addArea(name: "Home", weeklyBudgetMinutes: nil)
        let old = try await client.addArea(name: "Old", weeklyBudgetMinutes: 60)
        try await client.archiveArea(id: old.id)

        let report = try await client.addTask(TaskDraft(title: "Report", areaId: work.id, plannedDay: today, estimateMinutes: 90))
        _ = try await client.addTask(TaskDraft(title: "Slides", areaId: work.id, plannedDay: today))
        _ = try await client.addTask(TaskDraft(title: "Invoice", areaId: work.id, deadline: today.adding(days: -1)))
        _ = try await client.addTask(TaskDraft(title: "Hire", areaId: work.id, priority: .high))
        // Moved to a later day twice, ending today.
        let memo = try await client.addTask(TaskDraft(title: "Memo", areaId: work.id, plannedDay: today.adding(days: -2), estimateMinutes: 30))
        _ = try await client.planTask(id: memo.id, day: today.adding(days: -1))
        _ = try await client.planTask(id: memo.id, day: today)
        // Done tasks don't count as planned.
        let done = try await client.addTask(TaskDraft(title: "Done", areaId: work.id, plannedDay: today, estimateMinutes: 60))
        try await client.completeTask(id: done.id)
        // No area, overdue.
        _ = try await client.addTask(TaskDraft(title: "Taxes", deadline: today.adding(days: -3)))

        _ = try await client.startTimer(title: report.title, taskId: report.id)
        _ = try await client.stopTimer()
        return (client, created.workspace)
    }

    func testTheReviewMatchesTheCoreForTheFixture() async throws {
        let (client, workspace) = try await fixture()
        let now = Date()
        for zone in [TimeZone.current, TimeZone(identifier: "Pacific/Auckland")!] {
            var calendar = Calendar.current
            calendar.timeZone = zone
            let week = try XCTUnwrap(BregaReviewWeek.containing(now, calendar: calendar))
            let core = try await workspace.weeklyReview(week)
            let app = try await client.weeklyReview(containing: now, calendar: calendar)

            XCTAssertEqual(app.monday.description, core.monday)
            XCTAssertEqual(app.rows.count, core.areas.count)
            for (row, area) in zip(app.rows, core.areas) {
                XCTAssertEqual(row.areaId, area.areaId)
                XCTAssertEqual(row.name, area.name)
                XCTAssertEqual(row.isArchived, area.archived)
                XCTAssertEqual(row.budgetMinutes, area.budgetMinutes)
                XCTAssertEqual(row.tracked, TimeInterval(area.trackedSeconds))
                XCTAssertEqual(row.plannedMinutes, area.plannedMinutes)
                XCTAssertEqual(row.plannedTasks, area.plannedTasks)
                XCTAssertEqual(row.unestimated, area.unestimated)
                XCTAssertEqual(row.overdue, area.overdue)
                XCTAssertEqual(row.slipped, area.slipped)
                XCTAssertEqual(row.nothingPlanned, area.zeroPlanned)
                XCTAssertEqual(row.highPriorityUnplanned, area.highPriorityUnplanned)
            }
        }
    }

    func testTheFixtureShowsEachSignal() async throws {
        let (client, _) = try await fixture()
        let review = try await client.weeklyReview()

        XCTAssertEqual(Calendar(identifier: .iso8601).component(.weekday, from: review.monday.date()), 2, "weeks start on Monday")
        XCTAssertLessThanOrEqual(review.monday, Day.today())
        XCTAssertEqual(review.rows.map { $0.name ?? "No area" }, ["Home", "Work", "No area"], "archived area without activity is hidden")

        let work = try XCTUnwrap(review.rows.first { $0.name == "Work" })
        XCTAssertEqual(work.budgetMinutes, 600)
        XCTAssertEqual(work.plannedMinutes, 120)
        XCTAssertEqual(work.plannedTasks, 3)
        XCTAssertEqual(work.unestimated, 1)
        XCTAssertEqual(work.overdue, 1)
        XCTAssertEqual(work.slipped, 1)
        XCTAssertEqual(work.highPriorityUnplanned, 1)
        XCTAssertFalse(work.nothingPlanned)
        XCTAssertEqual(try XCTUnwrap(work.plannedShare), 0.2, accuracy: 0.0001)

        let home = try XCTUnwrap(review.rows.first { $0.name == "Home" })
        XCTAssertTrue(home.nothingPlanned)
        XCTAssertNil(home.plannedShare, "no budget, no bar")

        let none = try XCTUnwrap(review.rows.last)
        XCTAssertNil(none.areaId)
        XCTAssertEqual(none.overdue, 1)
    }
}
