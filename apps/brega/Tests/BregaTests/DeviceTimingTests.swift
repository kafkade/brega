import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// On-device data-path baseline (N-07, #244): each screen's load and each
/// action, through the app's client, on a vault with 5,000 tasks and
/// 50,000+ sync events. Times the core, the client, and mapping and
/// filtering into the app's models — everything but SwiftUI rendering.
///
/// Opt-in, because building the fixture takes minutes: set
/// `TEST_RUNNER_BREGA_DEVICE_TIMING=1` on the `xcodebuild test` command
/// (see docs/perf-a11y-baseline.md for the Mac and iPhone commands).
/// Without it the test is skipped, so CI never runs it.
final class DeviceTimingTests: XCTestCase {
    private static let tasks = 5_000
    private static let events = 50_000
    private static let areas = 20
    private static let timers = 2_000
    private static let habits = 10
    /// Fixture safety stop: about nine rounds reach 50,000 events.
    private static let maxRetitleRounds = 20
    private static let runs = 11
    /// N-07: lists render and actions complete in under 100 ms.
    private static let budget: Duration = .milliseconds(100)

    private var dir: URL?

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private struct Row {
        let name: String
        let median: Duration
        let max: Duration
    }

    func testScreensAndActionsOnALargeVault() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["BREGA_DEVICE_TIMING"] == "1",
            "Opt-in: set TEST_RUNNER_BREGA_DEVICE_TIMING=1 to run the device timing baseline."
        )

        let setup = ContinuousClock.now
        let (client, fixture) = try await buildFixture()
        log("fixture built in \(format(setup.duration(to: .now)))")

        let today = Day.today()
        let lists: [(String, TaskFilter)] = [
            ("Today", .today), ("Inbox", .inbox), ("Upcoming", .upcoming),
            ("Logbook", .logbook), ("Area", .area(id: fixture.areaId)),
        ]
        var rows: [Row] = []

        // MARK: Screens
        //
        // Each timed closure keeps what it loaded; checks that it loaded the
        // intended state run after the clock stops.

        for (name, filter) in lists {
            var shown: [TaskItem] = []
            rows.append(try await time("\(name) list") {
                shown = try await self.loadList(client, filter)
            } check: {
                XCTAssertFalse(shown.isEmpty, "\(name) list is empty")
            })
        }
        var detail: TaskItem?
        rows.append(try await time("Task details") {
            detail = try await self.loadDetail(client, fixture.taskId)
        } check: {
            XCTAssertEqual(detail?.id, fixture.taskId)
        })
        // A fresh client over the open vault: its first lookup of a task id
        // maps every task to find the sid. Doesn't include opening the vault.
        rows.append(try await time("Task details, fresh client") {
            detail = try await self.loadDetail(BregaCoreClient(workspace: fixture.workspace), fixture.taskId)
        } check: {
            XCTAssertEqual(detail?.id, fixture.taskId)
        })
        var timer: TimerScreen?
        rows.append(try await time("Timer screen") {
            timer = try await self.loadTimer(client)
        } check: {
            XCTAssertNil(timer?.running)
            XCTAssertNil(timer?.focusTaskTitle, "no focus session")
        })
        let focus = try await client.startFocus(taskId: fixture.taskId, cycles: 1)
        rows.append(try await time("Timer screen, focus on a task") {
            timer = try await self.loadTimer(client)
        } check: {
            XCTAssertNotNil(timer?.focusTaskTitle, "focus on the task shows its title")
        })
        _ = try await client.abortFocus(sid: focus.sid)
        let afterFocus = try await client.focusStatus()
        XCTAssertNil(afterFocus, "focus ended")
        var totals: TimeTotals?
        rows.append(try await time("Timer totals, this week") {
            totals = try await client.timeTotals(.thisWeek)
        } check: {
            XCTAssertGreaterThan(totals?.total ?? 0, 0)
        })
        rows.append(try await time("Weekly Review") {
            _ = try await client.weeklyReview()
        })
        var habits: [HabitItem] = []
        rows.append(try await time("Habits (no history)") {
            habits = try await client.listHabits(on: today)
        } check: {
            XCTAssertEqual(habits.count, Self.habits)
        })

        // MARK: Actions, each with the reload its screen does after

        var added = 0
        var addedId = ""
        var shown: [TaskItem] = []
        rows.append(try await time("Add task + Today reload") {
            added += 1
            addedId = try await client.addTask(TaskDraft(title: "Added \(added)", plannedDay: today)).id
            shown = try await self.loadList(client, .today)
        } check: {
            XCTAssertTrue(shown.contains { $0.id == addedId })
        })
        let toEdit = try await client.getTask(id: fixture.taskId)
        var edited = try XCTUnwrap(toEdit)
        var title = ""
        rows.append(try await time("Edit task + details reload") {
            var draft = TaskDraft(edited)
            draft.title = "Edited \(UUID().uuidString.prefix(8))"
            title = draft.title
            edited = try await client.updateTask(edited, to: draft)
            detail = try await self.loadDetail(client, fixture.taskId)
        } check: {
            XCTAssertEqual(detail?.title, title, "the reload shows the edit")
        })
        rows.append(try await time("Complete from Today + reload", reset: {
            try await client.reopenTask(id: fixture.todayTaskId)
            let today = try await self.loadList(client, .today)
            XCTAssertTrue(today.contains { $0.id == fixture.todayTaskId }, "reopened task is back in Today")
        }) {
            try await client.completeTask(id: fixture.todayTaskId)
            shown = try await self.loadList(client, .today)
        } check: {
            XCTAssertFalse(shown.contains { $0.id == fixture.todayTaskId })
            let task = try await client.getTask(id: fixture.todayTaskId)
            XCTAssertEqual(task?.status, .done)
        })
        var started = ""
        rows.append(try await time("Timer screen: start timer + reload", reset: {
            _ = try await client.stopTimer()
        }) {
            started = try await client.startTimer(title: "Bench", taskId: fixture.taskId).id
            timer = try await self.loadTimer(client)
        } check: {
            XCTAssertEqual(timer?.running?.id, started)
        })
        rows.append(try await time("Timer screen: stop timer + reload", reset: {
            started = try await client.startTimer(title: "Bench", taskId: fixture.taskId).id
        }) {
            _ = try await client.stopTimer()
            timer = try await self.loadTimer(client)
        } check: {
            XCTAssertNil(timer?.running)
            let blocks = try await client.listTimeBlocks()
            XCTAssertNotNil(blocks.first { $0.id == started }?.endedAt, "the started timer was stopped")
        })
        rows.append(try await time("Check off habit + reload (no history)", reset: {
            let habit = try await client.undoHabit(id: fixture.habitId, day: today)
            XCTAssertFalse(habit.doneToday)
        }) {
            _ = try await client.logHabit(id: fixture.habitId, day: today)
            habits = try await client.listHabits(on: today)
        } check: {
            XCTAssertEqual(habits.first { $0.id == fixture.habitId }?.doneToday, true)
        })
        rows.append(try await time("Undo habit + reload (no history)", reset: {
            let habit = try await client.logHabit(id: fixture.habitId, day: today)
            XCTAssertTrue(habit.doneToday)
        }) {
            _ = try await client.undoHabit(id: fixture.habitId, day: today)
            habits = try await client.listHabits(on: today)
        } check: {
            XCTAssertEqual(habits.first { $0.id == fixture.habitId }?.doneToday, false)
        })

        report(rows, events: fixture.events)
        let over = rows.filter { $0.median >= Self.budget }.map(\.name)
        XCTAssertTrue(over.isEmpty, "at or over the 100 ms budget: \(over)")
    }

    // MARK: - What the screens load

    /// Task list (`TaskListView.load`): tasks and areas side by side.
    private func loadList(_ client: BregaCoreClient, _ filter: TaskFilter) async throws -> [TaskItem] {
        async let tasks = client.listTasks(filter: filter)
        async let areas = client.listAreas()
        let (shown, _) = try await (tasks, areas)
        return shown
    }

    /// Task details (`TaskDetailView.load`).
    private func loadDetail(_ client: BregaCoreClient, _ id: String) async throws -> TaskItem? {
        let task = try await client.getTask(id: id)
        if let areaId = task?.areaId { _ = try await client.getArea(id: areaId) }
        _ = try await client.trackedTime(taskId: id)
        _ = try await client.currentTimer()
        return task
    }

    private struct TimerScreen {
        let running: TimeBlockItem?
        let focusTaskTitle: String?
    }

    /// Timer screen (`TimerViewModel.load`).
    private func loadTimer(_ client: BregaCoreClient) async throws -> TimerScreen {
        let running = try await client.currentTimer()
        _ = try await client.listTimeBlocks().filter { !$0.isRunning }
        _ = try await client.timeTotals(.today)
        var focusTaskTitle: String?
        if let taskId = try await client.focusStatus()?.taskId {
            focusTaskTitle = try await client.getTask(id: taskId)?.title
        }
        return TimerScreen(running: running, focusTaskTitle: focusTaskTitle)
    }

    // MARK: - Fixture

    private struct Fixture {
        let workspace: BregaWorkspace
        let areaId: String
        /// Open, in an area, with tracked time.
        let taskId: String
        /// Open, planned for today.
        let todayTaskId: String
        let habitId: String
        let events: Int
    }

    /// The same vault as `brega-uniffi/tests/perf_baseline.rs`, built
    /// through the public API: habits have no history (only today can be
    /// logged), and all timers are logged around now, so today's and this
    /// week's totals carry every block.
    private func buildFixture() async throws -> (BregaCoreClient, Fixture) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-timing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
        let created = try await BregaWorkspace.createVault(
            path: dir.appendingPathComponent("timing.bregavault").path, deviceLabel: "timing"
        )
        let workspace = created.workspace
        let client = BregaCoreClient(workspace: workspace)
        let today = Day.today()

        var areaIds: [String] = []
        for i in 0..<Self.areas {
            areaIds.append(try await client.addArea(name: "Area \(i)", weeklyBudgetMinutes: 600).id)
        }
        var sids: [UInt32] = []
        for i in 0..<Self.tasks {
            sids.append(try await workspace.addTask(Self.task(i, today: today, areaIds: areaIds)).sid)
            if i % 1_000 == 999 { log("tasks: \(i + 1)") }
        }
        // 40% done, for the Logbook.
        for (i, sid) in sids.enumerated() where i % 5 < 2 {
            _ = try await workspace.completeTask(sid: sid)
        }
        // Each start stops the previous timer; stop only the last.
        for i in 0..<Self.timers {
            _ = try await workspace.startTimer(BregaNewTimeBlock(
                title: "Work \(i)", taskSid: sids[i * 2 % Self.tasks], projectId: nil, notes: nil
            ))
        }
        if let running = try await workspace.currentTimer() {
            _ = try await workspace.stopTimer(sid: running.sid)
        }
        var habitId = ""
        for i in 0..<Self.habits {
            let habit = try await client.addHabit(title: "Habit \(i)", identity: nil)
            if i == 0 { habitId = habit.id }
        }
        log("timers: \(Self.timers), habits: \(Self.habits)")

        var events = try await workspace.collectSyncLocalChanges().count
        var round = 0
        while events < Self.events {
            round += 1
            XCTAssertLessThanOrEqual(round, Self.maxRetitleRounds, "sync events stopped growing")
            if round > Self.maxRetitleRounds { break }
            for sid in sids {
                var patch = BregaTaskPatch.empty
                patch.title = "Fixture task \(sid) r\(round)"
                _ = try await workspace.modifyTask(sid: sid, patch: patch)
            }
            events += try await workspace.collectSyncLocalChanges().count
            log("sync events: \(events)")
        }

        // Pick the tasks the screens act on, from what the app lists.
        let logbook = try await client.listTasks(filter: .logbook)
        XCTAssertGreaterThanOrEqual(logbook.count, Self.tasks * 2 / 5)
        // Area 2: its tasks (i ≡ 2 mod 20) are never among the completed ones.
        let inArea = try await client.listTasks(filter: .area(id: areaIds[2]))
        let detail = try XCTUnwrap(inArea.first, "no open task in an area")
        // Fixture timers last milliseconds; give the detail task a whole
        // second of tracked time so its details show some.
        _ = try await client.startTimer(title: detail.title, taskId: detail.id)
        try await Task.sleep(for: .milliseconds(1_100))
        _ = try await client.stopTimer()
        let tracked = try await client.trackedTime(taskId: detail.id)
        XCTAssertGreaterThan(tracked, 0)
        let planned = try await client.listTasks(filter: .today).first { $0.plannedDay != nil }

        let fixture = Fixture(
            workspace: workspace,
            areaId: areaIds[2],
            taskId: detail.id,
            todayTaskId: try XCTUnwrap(planned, "no task planned for today").id,
            habitId: habitId,
            events: events
        )
        log("fixture: \(Self.tasks) tasks, \(Self.areas) areas, \(Self.timers) bulk timers + 1 on the detail task, \(Self.habits) habits, \(events) events")
        return (client, fixture)
    }

    /// As in `perf_baseline.rs`: spread over four months around today, a
    /// third unplanned, some due, mixed priorities, half estimated.
    private static func task(_ i: Int, today: Day, areaIds: [String]) -> BregaNewTask {
        let offset = i % 120 - 60
        return BregaNewTask(
            title: "Fixture task \(i)",
            notes: i % 5 == 0 ? "Some notes about this task." : nil,
            status: nil,
            projectId: nil,
            areaId: i % 4 == 0 ? nil : areaIds[i % areaIds.count],
            headingId: nil,
            startDate: nil,
            deadline: i % 7 == 0 ? today.adding(days: offset + 3).description : nil,
            scheduledFor: i % 3 == 0 ? nil : today.adding(days: offset).description,
            recurrence: nil,
            priority: i % 4 == 0 ? .high : i % 4 == 1 ? .medium : nil,
            evening: false,
            udas: "{}",
            tags: [],
            estimateMinutes: i % 2 == 0 ? UInt32(30 + i % 8 * 15) : nil
        )
    }

    // MARK: - Timing and reporting

    /// Median and max of `runs` timings of `body`, after one warm-up.
    /// `reset` runs before each call and `check` after it, both outside the
    /// clock.
    private func time(
        _ name: String,
        reset: (() async throws -> Void)? = nil,
        _ body: () async throws -> Void,
        check: (() async throws -> Void)? = nil
    ) async throws -> Row {
        var samples: [Duration] = []
        for run in 0...Self.runs {
            try await reset?()
            let start = ContinuousClock.now
            try await body()
            let elapsed = start.duration(to: .now)
            try await check?()
            if run > 0 { samples.append(elapsed) }
        }
        samples.sort()
        return Row(name: name, median: samples[samples.count / 2], max: samples[samples.count - 1])
    }

    private func report(_ rows: [Row], events: Int) {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var text = "Device: \(Self.deviceModel()), \(os)\n"
        text += "Fixture: \(Self.tasks) tasks, \(events) sync events; median of \(Self.runs)\n\n"
        text += "Screen or action".padding(toLength: 42, withPad: " ", startingAt: 0)
            + "median".leftPadded(9) + "max".leftPadded(9) + "\n"
        for row in rows {
            text += row.name.padding(toLength: 42, withPad: " ", startingAt: 0)
                + format(row.median).leftPadded(9) + format(row.max).leftPadded(9) + "\n"
        }
        print(text)
        let attachment = XCTAttachment(string: text)
        attachment.name = "Device timings"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func log(_ message: String) {
        print("TIMING \(message)")
    }

    private func format(_ duration: Duration) -> String {
        let ms = Double(duration.components.seconds) * 1_000
            + Double(duration.components.attoseconds) / 1e15
        return String(format: "%.1f ms", ms)
    }

    /// The hardware model, e.g. "iPhone17,1" or "Mac16,7".
    private static func deviceModel() -> String {
        #if os(macOS)
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
    }
}

private extension String {
    func leftPadded(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
