import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Two app clients syncing through a shared in-memory transport (#242, R-07,
/// N-01), against the real core. The second device is a restore of the
/// first's backup, the app's way onto a new device today.
@MainActor
final class SyncTests: XCTestCase {
    private var dir: URL!
    private var transport: InMemorySyncTransport!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        transport = InMemorySyncTransport()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeState(_ name: String, debounce: Duration = .seconds(600)) -> AppState {
        AppState(
            location: LibraryLocation(path: dir.appendingPathComponent("\(name).bregavault").path),
            libraryKeys: .inMemory(),
            keyStore: InMemoryVaultKeyStore(),
            presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-sync-\(UUID().uuidString)") ?? .standard,
            alertCenter: SilentFocusAlertCenter(),
            syncTransport: transport,
            syncDebounce: debounce
        )
    }

    /// Device A (new vault) and device B (A's backup restored), both unlocked
    /// and idle.
    private func twoDevices(debounce: Duration = .seconds(600)) async throws -> (AppState, AppState) {
        let a = makeState("a", debounce: debounce)
        await a.createVault()
        let code = try XCTUnwrap(a.pendingRecoveryCode)
        _ = await a.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        XCTAssertEqual(a.phase, .unlocked)

        let made = await a.makeBackup()
        let temp = try XCTUnwrap(made)
        let b = makeState("b", debounce: debounce)
        let inspected = await b.inspectBackup(at: temp)
        await b.restoreBackup(try XCTUnwrap(inspected), code: code)
        a.backupSaved(temp, saved: false)
        XCTAssertEqual(b.phase, .unlocked)

        for s in [a, b] { await s.sync?.waitUntilIdle() }
        return (a, b)
    }

    /// Sync every device until a full pass stores nothing new.
    private func settle(_ states: [AppState]) async {
        for _ in 0..<4 {
            let before = await transport.blobs.count
            for s in states { await s.sync?.syncNow() }
            if await transport.blobs.count == before { return }
        }
        XCTFail("sync did not settle")
    }

    private func titles(_ s: AppState) async throws -> [String] {
        try await s.client.listTasks(filter: .inbox).map(\.title).sorted()
    }

    private func edit(_ s: AppState, _ id: String, _ change: (inout TaskDraft) -> Void) async throws {
        let found = try await s.client.getTask(id: id)
        let task = try XCTUnwrap(found)
        var draft = TaskDraft(task)
        change(&draft)
        _ = try await s.client.updateTask(task, to: draft)
        // Distinct edit times, so "later" is well defined.
        try await Task.sleep(for: .milliseconds(10))
    }

    func testTwoDevicesConverge() async throws {
        let (a, b) = try await twoDevices()
        _ = try await a.client.addTask(TaskDraft(title: "From A"))
        await a.sync?.syncNow()
        await b.sync?.syncNow()
        let onB = try await titles(b)
        XCTAssertEqual(onB, ["From A"])

        _ = try await b.client.addTask(TaskDraft(title: "From B"))
        await settle([a, b])
        for s in [a, b] {
            let all = try await titles(s)
            XCTAssertEqual(all, ["From A", "From B"])
            XCTAssertNil(s.sync?.lastError)
            XCTAssertNotNil(s.sync?.lastSyncedAt)
        }
    }

    func testOfflineEditsOnBothAndSameFieldEditsConverge() async throws {
        let (a, b) = try await twoDevices()
        let id = try await a.client.addTask(TaskDraft(title: "Plan trip")).id
        await settle([a, b])

        // Both offline: a disjoint edit, the same field on both (B later),
        // and a new task on each.
        await transport.setOffline(true)
        try await edit(a, id) { $0.notes = "Book flights" }
        try await edit(a, id) { $0.title = "Plan trip to Lisbon" }
        try await edit(b, id) { $0.title = "Plan trip to Tokyo" }
        _ = try await a.client.addTask(TaskDraft(title: "Only on A"))
        _ = try await b.client.addTask(TaskDraft(title: "Only on B"))
        for s in [a, b] {
            await s.sync?.syncNow()
            XCTAssertNotNil(s.sync?.lastError, "offline")
        }

        await transport.setOffline(false)
        await settle([a, b])
        for s in [a, b] {
            let found = try await s.client.getTask(id: id)
            let task = try XCTUnwrap(found)
            XCTAssertEqual(task.title, "Plan trip to Tokyo", "the later edit wins on both")
            XCTAssertEqual(task.notes, "Book flights", "the other device's field is kept")
            let all = try await titles(s)
            XCTAssertEqual(all, ["Only on A", "Only on B", "Plan trip to Tokyo"])
            XCTAssertNil(s.sync?.lastError)
        }
    }

    func testPayloadsHandedToTheTransportHoldNoPlaintext() async throws {
        let (a, b) = try await twoDevices()
        let marker = "PLAINTEXT-MARKER-242"
        _ = try await a.client.addTask(TaskDraft(title: marker, notes: marker))
        _ = try await b.client.addTask(TaskDraft(title: marker))
        await settle([a, b])

        let blobs = await transport.blobs
        XCTAssertFalse(blobs.isEmpty)
        let needle = Data(marker.utf8)
        for blob in blobs {
            XCTAssertNil(blob.data.range(of: needle), "blob data reveals the marker")
            XCTAssertFalse(blob.id.contains(marker), "blob id reveals the marker")
            XCTAssertNil(blob.data.range(of: Data("task".utf8)), "blob reveals the entity kind")
        }
        let onB = try await titles(b)
        XCTAssertEqual(onB.filter { $0 == marker }.count, 2, "and it still synced")
    }

    func testUnlockForegroundAndLocalChangesTriggerSync() async throws {
        let (a, b) = try await twoDevices(debounce: .zero)
        // Unlock synced A's new vault right away.
        let before = await transport.blobs.count
        XCTAssertGreaterThan(before, 0)

        // A local change syncs (after the debounce).
        _ = try await a.client.addTask(TaskDraft(title: "Changed"))
        a.dataDidChange()
        await a.sync?.waitUntilIdle()
        let after = await transport.blobs.count
        XCTAssertGreaterThan(after, before)

        // Coming to the foreground pulls it; applying it doesn't start
        // another round.
        let rounds = b.sync?.rounds ?? 0
        let version = b.dataVersion
        await b.becameActive()
        await b.sync?.waitUntilIdle()
        let onB = try await titles(b)
        XCTAssertEqual(onB, ["Changed"])
        XCTAssertEqual(b.sync?.rounds, rounds + 1)
        XCTAssertGreaterThan(b.dataVersion, version + 1, "the lists reload after remote changes")
    }

    func testAFailedPushIsSentOnTheNextSync() async throws {
        let (a, b) = try await twoDevices()
        await transport.setFailPushes(true)
        _ = try await a.client.addTask(TaskDraft(title: "Queued"))
        let attempts = await transport.pushAttempts
        await a.sync?.syncNow()
        XCTAssertNotNil(a.sync?.lastError)
        let attempted = await transport.pushAttempts
        XCTAssertGreaterThan(attempted, attempts, "the push was tried and failed")

        await transport.setFailPushes(false)
        await settle([a, b])
        XCTAssertNil(a.sync?.lastError)
        let onB = try await titles(b)
        XCTAssertEqual(onB, ["Queued"])
    }

    func testChangesFromPagesPulledBeforeAFailureAreShown() async throws {
        let (a, b) = try await twoDevices()
        // One blob per sync: six blobs, three pages.
        for i in 1...6 {
            _ = try await a.client.addTask(TaskDraft(title: "Task \(i)"))
            await a.sync?.syncNow()
        }
        // B's pull gets one page (two blobs), then the connection drops.
        await transport.failPulls(after: 1)
        let version = b.dataVersion
        await b.sync?.syncNow()
        XCTAssertNotNil(b.sync?.lastError)
        XCTAssertGreaterThan(b.dataVersion, version, "the lists reload for what arrived")

        await transport.failPulls(after: nil)
        await b.sync?.syncNow()
        let onB = try await titles(b)
        XCTAssertEqual(onB.count, 6)
    }

    func testATriggerQueuedBeforeLockingDoesNothingAfterUnlocking() async throws {
        let (a, _) = try await twoDevices(debounce: .zero)
        let rounds = a.sync?.rounds ?? 0
        a.dataDidChange()
        a.lock()
        // Unlock again: a new session.
        await a.unlock()
        XCTAssertEqual(a.phase, .unlocked)
        await a.sync?.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(100))
        await a.sync?.waitUntilIdle()
        XCTAssertEqual(a.sync?.rounds, rounds + 1, "only the unlock's own round")
    }

    func testLockingStopsASyncInFlight() async throws {
        let (a, _) = try await twoDevices()
        await transport.holdPulls()
        let round = Task { await a.sync?.syncNow() }
        while await transport.heldPullCount == 0 { await Task.yield() }
        XCTAssertEqual(a.sync?.isSyncing, true)

        a.lock()
        XCTAssertEqual(a.sync?.isSyncing, false)
        await transport.releasePulls()
        await round.value
        XCTAssertNil(a.sync?.lastError, "the stopped round's error is dropped")
        XCTAssertEqual(a.phase, .locked)

        // Locked: triggers do nothing.
        a.dataDidChange()
        await a.sync?.syncNow()
        XCTAssertEqual(a.sync?.isSyncing, false)
    }

    func testAnICloudNotificationSyncsOnlyWhileUnlocked() async throws {
        let (a, b) = try await twoDevices()
        _ = try await a.client.addTask(TaskDraft(title: "From A"))
        await a.sync?.syncNow()

        b.lock()
        let rounds = b.sync?.rounds ?? 0
        b.iCloudDidChange()
        await b.sync?.waitUntilIdle()
        XCTAssertEqual(b.sync?.rounds, rounds, "nothing syncs while locked")

        await b.unlock()
        await b.sync?.waitUntilIdle()
        let afterUnlock = b.sync?.rounds ?? 0
        _ = try await a.client.addTask(TaskDraft(title: "Later"))
        await a.sync?.syncNow()
        b.iCloudDidChange()
        await b.sync?.waitUntilIdle()
        XCTAssertEqual(b.sync?.rounds, afterUnlock + 1)
        let onB = try await titles(b)
        XCTAssertEqual(onB, ["From A", "Later"])
    }

    func testEachFailureShowsItsReasonAndSuccessClearsIt() async throws {
        let cases: [(Error, SyncPauseReason)] = [
            (SyncDatabaseError.notSignedIn, .notSignedIn),
            (SyncDatabaseError.quotaExceeded, .storageFull),
            (SyncDatabaseError.network, .offline),
            (SyncTransportError.needsNewerVersion, .needsNewerVersion),
            (BregaError.StorageError(message: "sync data needs a newer version of brega"), .needsNewerVersion),
            (BregaError.StorageError(message: "a change is too large to sync"), .changeTooLarge),
            (SyncPauseError(reason: .differentAccount), .differentAccount),
        ]
        for (error, reason) in cases {
            XCTAssertEqual(SyncCoordinator.reason(for: error), reason, "\(error)")
            XCTAssertFalse(reason.message.isEmpty)
        }

        let (a, _) = try await twoDevices()
        await transport.setOffline(true)
        await a.sync?.syncNow()
        guard case .paused? = a.sync?.status else { return XCTFail("paused while offline") }
        await transport.setOffline(false)
        await a.sync?.syncNow()
        guard case .idle(let at)? = a.sync?.status else { return XCTFail("idle after a good round") }
        XCTAssertNotNil(at)
    }
}
