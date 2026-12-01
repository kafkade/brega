import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Timers and time totals through the app client against the real core (#238).
final class TimeTrackingClientTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-time-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeClient() async throws -> BregaCoreClient {
        let path = dir.appendingPathComponent("t.bregavault").path
        let created = try await BregaWorkspace.createVault(path: path, deviceLabel: "test")
        return BregaCoreClient(workspace: created.workspace)
    }

    func testStartingATimerStopsTheRunningOne() async throws {
        let client = try await makeClient()
        let a = try await client.addTask(TaskDraft(title: "A"))
        let b = try await client.addTask(TaskDraft(title: "B"))

        let first = try await client.startTimer(title: a.title, taskId: a.id)
        let second = try await client.startTimer(title: b.title, taskId: b.id)

        let blocks = try await client.listTimeBlocks()
        XCTAssertEqual(blocks.filter(\.isRunning).map(\.id), [second.id])
        let stopped = try XCTUnwrap(blocks.first { $0.id == first.id })
        XCTAssertEqual(stopped.endedAt, second.startedAt, "no gap or overlap between them")
        let current = try await client.currentTimer()
        XCTAssertEqual(current?.taskId, b.id)

        _ = try await client.stopTimer()
        let none = try await client.currentTimer()
        XCTAssertNil(none)
    }

    func testTotalsByPeriodTaskAndArea() async throws {
        let client = try await makeClient()
        let area = try await client.addArea(name: "Work", weeklyBudgetMinutes: nil)
        let task = try await client.addTask(TaskDraft(title: "Report", areaId: area.id))
        _ = try await client.startTimer(title: task.title, taskId: task.id)

        // Evaluate a minute ahead so the running timer has whole seconds.
        let soon = Date().addingTimeInterval(60)
        for period in TimePeriod.allCases {
            let totals = try await client.timeTotals(period, containing: soon, calendar: .current)
            XCTAssertGreaterThanOrEqual(totals.total, 59, "\(period)")
            XCTAssertEqual(totals.tasks.first?.taskId, task.id)
            XCTAssertEqual(totals.tasks.first?.title, "Report")
            XCTAssertEqual(totals.areas.first?.areaId, area.id)
            XCTAssertEqual(totals.areas.first?.name, "Work")
        }

        let earlier = try await client.timeTotals(
            .today, containing: Date().addingTimeInterval(-2 * 86_400), calendar: .current
        )
        XCTAssertEqual(earlier, .empty, "a timer started now isn't in an earlier day")

        let tracked = try await client.trackedTime(taskId: task.id)
        XCTAssertLessThan(tracked, 60, "counts the just-started timer up to now")
    }
}
