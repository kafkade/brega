import Foundation
import XCTest

@testable import Brega

/// Which tasks each list shows and in what order (#236, R-02), and `Day`.
final class TaskListsTests: XCTestCase {
    private let today = Day(year: 2026, month: 3, day: 10)!
    private var yesterday: Day { Day(year: 2026, month: 3, day: 9)! }
    private var tomorrow: Day { Day(year: 2026, month: 3, day: 11)! }

    private func task(
        _ title: String, status: TaskStatus = .pending, area: String? = nil,
        planned: Day? = nil, due: Day? = nil, priority: Priority? = nil,
        created: TimeInterval = 0, done: TimeInterval? = nil
    ) -> TaskItem {
        TaskItem(
            id: title, sid: 0, title: title, notes: nil, status: status, areaId: area,
            plannedDay: planned, deadline: due, estimateMinutes: nil, priority: priority,
            createdAt: Date(timeIntervalSince1970: created),
            modifiedAt: Date(timeIntervalSince1970: created),
            doneAt: done.map(Date.init(timeIntervalSince1970:))
        )
    }

    private func titles(_ tasks: [TaskItem], _ filter: TaskFilter) -> [String] {
        tasks.applying(filter, today: today, activeAreaIds: ["a", "b"]).map(\.title)
    }

    func testTodayIncludesPlannedOrDueTodayAndOverdue() {
        let tasks = [
            task("planned today", planned: today),
            task("planned yesterday", planned: yesterday),
            task("due today", due: today),
            task("overdue, planned later", planned: tomorrow, due: yesterday),
            task("planned tomorrow", planned: tomorrow),
            task("unplanned"),
            task("done today", status: .done, planned: today),
            task("someday today", status: .someday, planned: today),
        ]
        XCTAssertEqual(
            Set(titles(tasks, .today)),
            ["planned today", "planned yesterday", "due today", "overdue, planned later"]
        )
    }

    func testInboxIsUnplannedWithoutArea() {
        let tasks = [
            task("loose"),
            task("in area", area: "a"),
            task("planned", planned: tomorrow),
            task("due only", due: tomorrow),
            task("cancelled", status: .cancelled),
        ]
        XCTAssertEqual(titles(tasks, .inbox), ["loose", "due only"])
    }

    func testInboxIncludesUnplannedTasksOfArchivedAreas() {
        let tasks = [
            task("active area", area: "a"),
            task("archived area", area: "gone"),
            task("archived, planned", area: "gone", planned: tomorrow),
        ]
        let inbox = tasks.applying(.inbox, today: today, activeAreaIds: ["a"]).map(\.title)
        XCTAssertEqual(inbox, ["archived area"])
    }

    func testUpcomingIsPlannedAfterTodayInDayOrder() {
        let later = tomorrow.adding(days: 3)
        let tasks = [
            task("later", planned: later),
            task("tomorrow", planned: tomorrow),
            task("today", planned: today),
            task("done", status: .done, planned: tomorrow),
        ]
        XCTAssertEqual(titles(tasks, .upcoming), ["tomorrow", "later"])
    }

    func testLogbookIsClosedNewestFirst() {
        let tasks = [
            task("old", status: .done, done: 100),
            task("new", status: .done, done: 200),
            task("cancelled", status: .cancelled, created: 150),
            task("open"),
        ]
        XCTAssertEqual(titles(tasks, .logbook), ["new", "cancelled", "old"])
    }

    func testAreaSortsPlannedFirstThenPriorityThenCreated() {
        let tasks = [
            task("unplanned low", area: "a", priority: .low, created: 1),
            task("unplanned high", area: "a", priority: .high, created: 2),
            task("unplanned none", area: "a", created: 0),
            task("planned", area: "a", planned: tomorrow),
            task("other area", area: "b"),
            task("done", status: .done, area: "a"),
        ]
        XCTAssertEqual(
            titles(tasks, .area(id: "a")),
            ["planned", "unplanned high", "unplanned low", "unplanned none"]
        )
    }

    func testDayParsesStoredValues() {
        XCTAssertEqual(Day(stored: "2026-03-10"), today)
        XCTAssertEqual(Day(stored: "2026-03-10T09:30"), today)
        XCTAssertEqual(Day(stored: "2026-03-10T23:00:00.000000000Z"), today)
        XCTAssertNil(Day(stored: "2026-02-30"))
        XCTAssertNil(Day(stored: "2026-3-10"))
        XCTAssertNil(Day(stored: "2026-03-10 09:30"))
        XCTAssertNil(Day(stored: "tomorrow"))
        XCTAssertNil(Day(stored: nil))
        XCTAssertEqual(today.description, "2026-03-10")
    }

    func testDayArithmeticCrossesMonthAndYear() {
        XCTAssertEqual(Day(year: 2026, month: 2, day: 28)!.adding(days: 1), Day(year: 2026, month: 3, day: 1))
        XCTAssertEqual(Day(year: 2026, month: 12, day: 31)!.adding(days: 1), Day(year: 2027, month: 1, day: 1))
        XCTAssertTrue(yesterday < today && today < tomorrow)
    }

    func testDurationTextUsesTheCoreGrammar() throws {
        XCTAssertEqual(try DurationText.parse("1h30m").get(), 90)
        XCTAssertEqual(try DurationText.parse("45m").get(), 45)
        XCTAssertEqual(DurationText.format(90), "1h30m")
        guard case .failure(let error) = DurationText.parse("soon") else {
            return XCTFail("expected an error")
        }
        XCTAssertFalse(error.message.isEmpty)
    }
}
