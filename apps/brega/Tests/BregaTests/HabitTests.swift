import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Habits and streaks (#239, R-06) through the app client against the real
/// core.
@MainActor
final class HabitTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-habits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeClient() async throws -> BregaCoreClient {
        let path = dir.appendingPathComponent("h.bregavault").path
        let created = try await BregaWorkspace.createVault(path: path, deviceLabel: "test")
        return BregaCoreClient(workspace: created.workspace)
    }

    func testLogOncePerDayUndoAndStreakThroughTheNextDay() async throws {
        let client = try await makeClient()
        let today = Day.today()
        let habit = try await client.addHabit(title: "Read", identity: "I'm a reader")

        let listed = try await client.listHabits(on: today)
        XCTAssertEqual(listed.map(\.title), ["Read"])
        XCTAssertEqual(listed.first?.trackable, true)
        XCTAssertEqual(listed.first?.doneToday, false)

        let done = try await client.logHabit(id: habit.id, day: today)
        let again = try await client.logHabit(id: habit.id, day: today)
        XCTAssertTrue(done.doneToday)
        XCTAssertEqual(again.xp, 1, "a day counts once")
        XCTAssertEqual(again.streakCurrent, 1)

        // Tomorrow, before logging: the streak is still alive.
        let tomorrow = try await client.habit(id: habit.id, on: today.adding(days: 1))
        XCTAssertEqual(tomorrow?.doneToday, false)
        XCTAssertEqual(tomorrow?.streakCurrent, 1)
        // The day after: a day was missed.
        let later = try await client.habit(id: habit.id, on: today.adding(days: 2))
        XCTAssertEqual(later?.streakCurrent, 0)
        XCTAssertEqual(later?.streakBest, 1)

        let undone = try await client.undoHabit(id: habit.id, day: today)
        XCTAssertFalse(undone.doneToday)
        XCTAssertEqual(undone.streakCurrent, 0)
    }

    func testArchivedHabitsLeaveTheList() async throws {
        let client = try await makeClient()
        let habit = try await client.addHabit(title: "Stretch", identity: nil)
        try await client.archiveHabit(id: habit.id)
        let listed = try await client.listHabits(on: .today())
        XCTAssertTrue(listed.isEmpty)
    }

    func testTheViewModelTogglesTheDayShown() async throws {
        let client = try await makeClient()
        var changes = 0
        let vm = HabitsViewModel(client: client) { changes += 1 }
        let added = await vm.add(title: "Walk", identity: nil)
        XCTAssertTrue(added)
        await vm.load(day: .today())
        let habit = try XCTUnwrap(vm.habits.first)

        await vm.toggle(habit)
        XCTAssertEqual(vm.habits.first?.doneToday, true)
        await vm.toggle(try XCTUnwrap(vm.habits.first))
        XCTAssertEqual(vm.habits.first?.doneToday, false)
        XCTAssertEqual(changes, 3)
    }

    func testATapOnARowFromYesterdayReloadsInsteadOfLogging() async throws {
        let client = try await makeClient()
        let vm = HabitsViewModel(client: client)
        _ = await vm.add(title: "Walk", identity: nil)
        let today = Day.today()
        // The list was loaded before midnight and is still on screen.
        await vm.load(day: today.adding(days: -1))
        let stale = try XCTUnwrap(vm.habits.first)

        await vm.toggle(stale, today: today)

        XCTAssertEqual(vm.habits.first?.day, today, "reloaded for today")
        XCTAssertEqual(vm.habits.first?.doneToday, false, "nothing logged")
        let yesterday = try await client.habit(id: stale.id, on: today.adding(days: -1))
        XCTAssertEqual(yesterday?.doneToday, false)
    }
}
