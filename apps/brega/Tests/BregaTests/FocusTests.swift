import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Focus (#237, R-03, R-05) through the app client and `AppState` against
/// the real core, with a fake notification center.
@MainActor
final class FocusTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeClient() async throws -> BregaCoreClient {
        let path = dir.appendingPathComponent("f.bregavault").path
        let created = try await createTestLibrary(path: path, deviceLabel: "test")
        return BregaCoreClient(workspace: created.workspace)
    }

    /// An unlocked `AppState` whose alerts go to `center`.
    private func makeState(center: RecordingAlertCenter) async throws -> AppState {
        let state = AppState(
            location: LibraryLocation(path: dir.appendingPathComponent("s.bregavault").path),
            libraryKeys: .inMemory(),
            keyStore: InMemoryVaultKeyStore(),
            presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-focus-\(UUID().uuidString)") ?? .standard,
            alertCenter: center
        )
        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode)
        _ = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        XCTAssertEqual(state.phase, .unlocked)
        return state
    }

    // MARK: - Client against the core

    func testFocusOnATaskStopsItsTimerLogsTimeAndCreditsAnOptedInHabit() async throws {
        let client = try await makeClient()
        let task = try await client.addTask(TaskDraft(title: "Write"))
        let habit = try await client.addHabit(title: "Deep work", identity: nil)
        let opted = try await client.setHabitFocusCredit(id: habit.id, enabled: true)
        XCTAssertTrue(opted.focusCredit)
        _ = try await client.startTimer(title: "Email", taskId: nil)

        let session = try await client.startFocus(taskId: task.id, cycles: 1)
        let timer = try await client.currentTimer()
        XCTAssertNil(timer, "focus stopped the timer")
        let end = try XCTUnwrap(session.phaseEndsAt)
        XCTAssertEqual(end.timeIntervalSince(session.startedAt), 25 * 60, accuracy: 1)

        try await Task.sleep(for: .milliseconds(30))
        let paused = try await client.pauseFocus(sid: session.sid)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertNil(paused.phaseEndsAt)
        XCTAssertEqual(paused.remaining(at: Date().addingTimeInterval(3600)), paused.remainingWhenRead, "frozen")

        let logged = try await client.listTimeBlocks().filter { $0.taskId == task.id && !$0.isRunning }
        XCTAssertEqual(logged.count, 1)
        let block = try XCTUnwrap(logged.first)
        XCTAssertEqual(block.startedAt.timeIntervalSince(session.startedAt), 0, accuracy: 0.001)
        XCTAssertLessThan(block.duration, 5)
        let credited = try await client.habit(id: habit.id, on: .today())
        XCTAssertEqual(credited?.doneToday, true, "focus logged the habit")

        _ = try await client.resumeFocus(sid: session.sid)
        try await client.completeTask(id: task.id)
        let after = try await client.focusStatus()
        XCTAssertNil(after, "completing the task stopped its focus")
    }

    func testAStaleCommandDoesNotActOnAnotherSession() async throws {
        let client = try await makeClient()
        let first = try await client.startFocus(taskId: nil, cycles: 1)
        let second = try await client.startFocus(taskId: nil, cycles: 1)
        do {
            _ = try await client.pauseFocus(sid: first.sid)
            XCTFail("the first session was stopped when the second started")
        } catch {}
        let current = try await client.focusStatus()
        XCTAssertEqual(current?.sid, second.sid)
        XCTAssertEqual(current?.state, .working)
    }

    // MARK: - Alerts

    func testAlertsFollowTheSession() async throws {
        let center = RecordingAlertCenter()
        let state = try await makeState(center: center)

        let session = try await state.startFocus(taskId: nil, cycles: 2)
        await state.refreshFocus()
        let scheduled = await center.current
        let end = try XCTUnwrap(session.phaseEndsAt)
        XCTAssertEqual(scheduled.map(\.id), [FocusAlerts.phaseEnd, FocusAlerts.breakEnd])
        XCTAssertEqual(scheduled[0].fireDate.timeIntervalSince(end), 0, accuracy: 0.01)
        XCTAssertEqual(scheduled[1].fireDate.timeIntervalSince(end), 5 * 60, accuracy: 0.01)

        _ = try await state.client.pauseFocus(sid: session.sid)
        await state.refreshFocus()
        let paused = await center.current
        XCTAssertTrue(paused.isEmpty, "no alert while paused")
    }

    func testOverlappingRefreshesEndWithTheLatestState() async throws {
        let center = RecordingAlertCenter(delay: .milliseconds(80))
        let state = try await makeState(center: center)
        let session = try await state.startFocus(taskId: nil)

        // A refresh that reads "working" is still scheduling when the session
        // pauses and another refresh starts.
        async let first: Void = state.refreshFocus()
        try await Task.sleep(for: .milliseconds(10))
        _ = try await state.client.pauseFocus(sid: session.sid)
        async let second: Void = state.refreshFocus()
        _ = await (first, second)

        let pending = await center.current
        XCTAssertTrue(pending.isEmpty, "no alert left for a paused session")
        XCTAssertEqual(state.activeFocus?.state, .paused)
    }

    func testAlertPlanForEachPhase() {
        let now = Date()
        var s = FocusSessionItem(
            id: "f", sid: 1, startedAt: now, endedAt: nil, taskId: nil, plannedCycles: 4,
            completedCycles: 3, state: .working, workMinutes: 25, shortBreakMinutes: 5,
            longBreakMinutes: 15, cyclesBeforeLongBreak: 4, phaseEndsAt: now.addingTimeInterval(60)
        )
        XCTAssertEqual(FocusAlerts.plan(for: s, now: now).map(\.title), ["Focus complete"], "last interval")

        s.plannedCycles = 8
        let plan = FocusAlerts.plan(for: s, now: now)
        XCTAssertEqual(plan.last?.fireDate, now.addingTimeInterval(60 + 15 * 60), "4th interval: long break")
        s.completedCycles = 2
        XCTAssertEqual(FocusAlerts.plan(for: s, now: now).last?.fireDate, now.addingTimeInterval(60 + 5 * 60))

        s.state = .shortBreak
        XCTAssertEqual(FocusAlerts.plan(for: s, now: now).map(\.id), [FocusAlerts.breakEnd])

        s.phaseEndsAt = now.addingTimeInterval(-1)
        XCTAssertTrue(FocusAlerts.plan(for: s, now: now).isEmpty, "already over")
        XCTAssertTrue(FocusAlerts.plan(for: nil, now: now).isEmpty)
    }
}

/// Keeps the alerts that would be pending. Like the system center, it can
/// suspend between removing old alerts and adding new ones.
actor RecordingAlertCenter: FocusAlertCenter {
    private(set) var current: [FocusAlert] = []
    private let delay: Duration

    init(delay: Duration = .zero) {
        self.delay = delay
    }

    nonisolated func authorize() async -> Bool { true }

    func replace(ids: [String], with alerts: [FocusAlert]) async throws {
        current.removeAll { ids.contains($0.id) }
        if delay > .zero { try await Task.sleep(for: delay) }
        current += alerts
    }
}
