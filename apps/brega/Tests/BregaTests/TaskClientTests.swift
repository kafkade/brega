import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Tasks and areas through the app client against the real core (#236).
final class TaskClientTests: XCTestCase {
    private var dir: URL!
    private var path: String!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-tasks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("t.bregavault").path
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A client on a new library, and the library's key.
    private func makeClient() async throws -> (client: BregaCoreClient, vaultKey: Data) {
        let created = try await createTestLibrary(path: path, deviceLabel: "test")
        return (BregaCoreClient(workspace: created.workspace), created.key)
    }

    func testAddStoresEveryFieldAndListsFollowThem() async throws {
        let (client, _) = try await makeClient()
        let area = try await client.addArea(name: "Work", weeklyBudgetMinutes: 600)
        let today = Day.today()
        let due = today.adding(days: 3)

        let task = try await client.addTask(TaskDraft(
            title: "Write report", notes: "draft first", areaId: area.id,
            plannedDay: today, deadline: due, estimateMinutes: 90, priority: .high
        ))
        let fetched = try await client.getTask(id: task.id)
        let read = try XCTUnwrap(fetched)
        XCTAssertEqual(read.title, "Write report")
        XCTAssertEqual(read.notes, "draft first")
        XCTAssertEqual(read.areaId, area.id)
        XCTAssertEqual(read.plannedDay, today)
        XCTAssertEqual(read.deadline, due)
        XCTAssertEqual(read.estimateMinutes, 90)
        XCTAssertEqual(read.priority, .high)

        let inToday = try await client.listTasks(filter: .today)
        let inArea = try await client.listTasks(filter: .area(id: area.id))
        let inInbox = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(inToday.contains { $0.id == task.id })
        XCTAssertTrue(inArea.contains { $0.id == task.id })
        XCTAssertFalse(inInbox.contains { $0.id == task.id })
    }

    func testUpdateClearsFieldsAndPlanAndAssignChangeOneField() async throws {
        let (client, _) = try await makeClient()
        let area = try await client.addArea(name: "Home", weeklyBudgetMinutes: nil)
        let task = try await client.addTask(TaskDraft(
            title: "Fix tap", notes: "kitchen", areaId: area.id, plannedDay: .today(),
            deadline: .today(), estimateMinutes: 30, priority: .low
        ))

        let cleared = try await client.updateTask(task, to: TaskDraft(title: "Fix the tap"))
        XCTAssertEqual(cleared.title, "Fix the tap")
        XCTAssertNil(cleared.notes)
        XCTAssertNil(cleared.areaId)
        XCTAssertNil(cleared.plannedDay)
        XCTAssertNil(cleared.deadline)
        XCTAssertNil(cleared.estimateMinutes)
        XCTAssertNil(cleared.priority)
        let inbox = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(inbox.contains { $0.id == task.id })

        let tomorrow = Day.today().adding(days: 1)
        let planned = try await client.planTask(id: task.id, day: tomorrow)
        XCTAssertEqual(planned.plannedDay, tomorrow)
        let upcoming = try await client.listTasks(filter: .upcoming)
        XCTAssertTrue(upcoming.contains { $0.id == task.id })

        let assigned = try await client.assignTask(id: task.id, areaId: area.id)
        XCTAssertEqual(assigned.areaId, area.id)
        XCTAssertEqual(assigned.plannedDay, tomorrow, "assigning keeps the plan")
        let unplanned = try await client.planTask(id: task.id, day: nil)
        XCTAssertNil(unplanned.plannedDay)
        XCTAssertEqual(unplanned.areaId, area.id, "planning keeps the area")
    }

    func testCompleteReopenAndDelete() async throws {
        let (client, _) = try await makeClient()
        let task = try await client.addTask(TaskDraft(title: "Call", plannedDay: .today()))

        try await client.completeTask(id: task.id)
        var today = try await client.listTasks(filter: .today)
        var logbook = try await client.listTasks(filter: .logbook)
        XCTAssertFalse(today.contains { $0.id == task.id })
        XCTAssertTrue(logbook.contains { $0.id == task.id })

        try await client.reopenTask(id: task.id)
        today = try await client.listTasks(filter: .today)
        logbook = try await client.listTasks(filter: .logbook)
        XCTAssertTrue(today.contains { $0.id == task.id })
        XCTAssertFalse(logbook.contains { $0.id == task.id })

        try await client.deleteTask(id: task.id)
        let gone = try await client.getTask(id: task.id)
        XCTAssertNil(gone)
    }

    func testAreasBudgetsAndArchive() async throws {
        let (client, _) = try await makeClient()
        let area = try await client.addArea(name: "Health", weeklyBudgetMinutes: 180)
        XCTAssertEqual(area.weeklyBudgetMinutes, 180)

        let renamed = try await client.updateArea(id: area.id, name: "Fitness", weeklyBudgetMinutes: 240)
        XCTAssertEqual(renamed.name, "Fitness")
        XCTAssertEqual(renamed.weeklyBudgetMinutes, 240)
        let noBudget = try await client.updateArea(id: area.id, name: "Fitness", weeklyBudgetMinutes: nil)
        XCTAssertNil(noBudget.weeklyBudgetMinutes)

        let open = try await client.addTask(TaskDraft(title: "Run", areaId: area.id))
        let done = try await client.addTask(TaskDraft(title: "Swim", areaId: area.id))
        try await client.completeTask(id: done.id)
        try await client.archiveArea(id: area.id)
        let areas = try await client.listAreas()
        XCTAssertFalse(areas.contains { $0.id == area.id })
        var inbox = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(inbox.contains { $0.id == open.id }, "open tasks stay reachable")
        let kept = try await client.getTask(id: open.id)
        XCTAssertEqual(kept?.areaId, area.id, "tasks keep the area for history")
        let archived = try await client.getArea(id: area.id)
        XCTAssertEqual(archived?.isArchived, true)

        try await client.reopenTask(id: done.id)
        inbox = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(inbox.contains { $0.id == done.id }, "a reopened task is reachable too")
    }

    func testEditingLeavesUnchangedFieldsAsStored() async throws {
        let created = try await createTestLibrary(path: path, deviceLabel: "test")
        let workspace = created.workspace
        let client = BregaCoreClient(workspace: workspace)
        // Another client may store a planned day with a time.
        let task = try await client.addTask(TaskDraft(title: "Standup"))
        var patch = BregaTaskPatch.empty
        patch.scheduledFor = "2026-06-20T14:30"
        _ = try await workspace.modifyTask(sid: task.sid, patch: patch)
        let fetched = try await client.getTask(id: task.id)
        let stored = try XCTUnwrap(fetched)
        XCTAssertEqual(stored.plannedDay, Day(year: 2026, month: 6, day: 20))

        var draft = TaskDraft(stored)
        draft.title = "Daily standup"
        _ = try await client.updateTask(stored, to: draft)
        let raw = try await workspace.getTask(sid: task.sid)
        XCTAssertEqual(raw?.title, "Daily standup")
        XCTAssertEqual(raw?.scheduledFor, "2026-06-20T14:30", "the time survives an unrelated edit")
    }

    func testTasksSurviveReopeningTheVault() async throws {
        let (client, vaultKey) = try await makeClient()
        let area = try await client.addArea(name: "Work", weeklyBudgetMinutes: 60)
        _ = try await client.addTask(TaskDraft(
            title: "Persisted", areaId: area.id, plannedDay: .today(), estimateMinutes: 25
        ))
        try await client.lock()

        let reopened = try await BregaWorkspace.openLibrary(folder: path, key: vaultKey)
        let again = BregaCoreClient(workspace: reopened)
        let tasks = try await again.listTasks(filter: .today)
        let task = try XCTUnwrap(tasks.first { $0.title == "Persisted" })
        XCTAssertEqual(task.estimateMinutes, 25)
        XCTAssertEqual(task.areaId, area.id)
        let areas = try await again.listAreas()
        XCTAssertEqual(areas.first?.weeklyBudgetMinutes, 60)
    }
}
