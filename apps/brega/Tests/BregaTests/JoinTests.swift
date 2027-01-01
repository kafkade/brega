import Foundation
import XCTest

@testable import Brega
import BregaSwift

// The in-memory iCloud zone exists in debug builds only; Release test runs
// (the on-device timings, N-07) leave these tests out.
#if DEBUG

/// A second device joining the vault in iCloud, recovery with the code, and
/// a device whose own vault differs from iCloud's (spec 001 Stories 1 and 3,
/// FR-002–FR-005, FR-012, FR-013).
@MainActor
final class JoinTests: XCTestCase {
    private var h: ICloudHarness!

    override func setUp() async throws {
        h = try ICloudHarness()
    }

    override func tearDown() async throws {
        h.cleanUp()
    }

    /// Device A with a vault in iCloud holding two tasks.
    private func deviceA() async throws -> (AppState, InMemoryVaultKeyStore, String) {
        let keys = InMemoryVaultKeyStore()
        let a = h.makeState("a", keyStore: keys)
        let code = try await h.firstDevice(a)
        _ = try await a.client.addTask(TaskDraft(title: "Plan trip"))
        _ = try await a.client.addTask(TaskDraft(title: "Book flights"))
        await a.sync?.syncNow()
        XCTAssertNil(a.sync?.lastError)
        return (a, keys, code)
    }

    // MARK: - Story 1

    func testASecondDeviceOffersTheICloudVaultAndJoinsIt() async throws {
        let (a, keysA, _) = try await deviceA()
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        XCTAssertEqual(b.phase, .welcome)

        await b.checkICloud()
        guard case .found(_, let joinable) = b.iCloudCheck else { return XCTFail("\(b.iCloudCheck)") }
        XCTAssertNotNil(joinable, "the synced key opens it")
        XCTAssertTrue(b.createNeedsConfirmation, "never create a second vault silently")
        await b.createVault()
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.path("b")))

        await b.joinICloudVault()
        XCTAssertEqual(b.phase, .unlocked)
        let onB = try await h.titles(b)
        XCTAssertEqual(onB, ["Book flights", "Plan trip"])
        let libraryB = try XCTUnwrap(b.libraryId)
        XCTAssertNotEqual(libraryB, a.libraryId, "a new library")
        XCTAssertEqual(h.libraryKeys("b").exists(libraryB), .exists, "with its own key")
        XCTAssertEqual(b.location.currentLibrary(), libraryB)

        // Both ways from here.
        _ = try await b.client.addTask(TaskDraft(title: "From the Mac"))
        await h.settle([a, b])
        let onA = try await h.titles(a)
        XCTAssertEqual(onA, ["Book flights", "From the Mac", "Plan trip"])
    }

    func testCancellingThePresenceCheckStoresNothing() async throws {
        let (_, keysA, _) = try await deviceA()
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB, presence: FixedUserPresenceCheck(result: .cancelled))
        await b.checkICloud()
        await b.joinICloudVault()
        XCTAssertEqual(b.phase, .welcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.path("b")))
        XCTAssertEqual(h.libraryKeys("b").libraries(), [], "no key made")
    }

    func testAnInterruptedJoinNeverBecomesTheLibrary() async throws {
        let (_, keysA, _) = try await deviceA()
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await b.checkICloud()
        // The connection drops mid-join.
        await h.database.setFailure(.network)
        await b.joinICloudVault()
        XCTAssertEqual(b.phase, .welcome)
        XCTAssertNotNil(b.errorMessage)
        XCTAssertNil(b.location.currentLibrary(), "the half-joined library isn't this device's")

        // Relaunching doesn't adopt it either: it waits for the erase (spec 003, Phase 10).
        let relaunch = h.makeState("b", keyStore: keysB)
        XCTAssertEqual(relaunch.phase, .welcome)
    }

    func testWhenICloudCantBeCheckedCreatingNeedsConfirmation() async throws {
        let b = h.makeState("b")
        await h.database.setFailure(.network)
        await b.checkICloud()
        guard case .failed = b.iCloudCheck else { return XCTFail("\(b.iCloudCheck)") }
        await b.createVault()
        XCTAssertNil(b.pendingRecoveryCode, "not without confirmation")
        await b.createVault(confirmed: true)
        XCTAssertNotNil(b.pendingRecoveryCode)
    }

    // MARK: - Story 3

    func testAFreshDeviceRecoversWithTheCode() async throws {
        let (_, _, code) = try await deviceA()
        let c = h.makeState("c")
        await c.checkICloud()
        guard case .found(_, let joinable) = c.iCloudCheck else { return XCTFail("\(c.iCloudCheck)") }
        XCTAssertNil(joinable, "no synced key here")

        let other = h.makeState("other")
        await other.createVault(confirmed: true)
        let wrong = try XCTUnwrap(other.pendingRecoveryCode)
        await c.recoverFromICloud(code: wrong)
        XCTAssertEqual(c.phase, .welcome)
        XCTAssertEqual(c.errorMessage, "That recovery code doesn't open this vault.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.path("c")))

        await c.recoverFromICloud(code: code)
        XCTAssertEqual(c.phase, .unlocked)
        let onC = try await h.titles(c)
        XCTAssertEqual(onC, ["Book flights", "Plan trip"])
    }

    func testAResetCodeRetiresTheOldOneEverywhere() async throws {
        let (a, keysA, oldCode) = try await deviceA()
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await b.checkICloud()
        await b.joinICloudVault()

        await a.resetRecoveryCode()
        let newCode = try XCTUnwrap(a.pendingRecoveryCode)
        _ = await a.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: newCode))
        await h.settle([a, b])

        // A fresh device: only the new code works.
        let c = h.makeState("c")
        await c.checkICloud()
        await c.recoverFromICloud(code: oldCode)
        XCTAssertNotEqual(c.phase, .unlocked)
        await c.recoverFromICloud(code: newCode)
        XCTAssertEqual(c.phase, .unlocked)

        // B adopted the new slot: only the new code is its vault's.
        b.lock()
        let libraryB = try XCTUnwrap(b.libraryId)
        guard case .found(let keyB) = h.libraryKeys("b").read(libraryB, prompt: nil) else {
            return XCTFail("B has no key")
        }
        let ws = try await BregaWorkspace.openLibrary(folder: b.location.folder(for: libraryB).path, key: keyB)
        _ = try await ws.sealICloudHeaders(recoveryCode: newCode)
        do {
            _ = try await ws.sealICloudHeaders(recoveryCode: oldCode)
            XCTFail("the old code must not be B's")
        } catch BregaError.InvalidCredentials {}
    }

    func testAVaultFromBeforeICloudClaimsTheZoneAndSetsUpRecoveryWithItsCode() async throws {
        // A vault made without iCloud (an older build), then opened by one
        // with it.
        let keys = InMemoryVaultKeyStore()
        let defaults = UserDefaults(suiteName: "brega-old-\(UUID().uuidString)")!
        let old = AppState(
            location: LibraryLocation(path: h.path("old")), libraryKeys: h.libraryKeys("old"),
            keyStore: keys, presence: FixedUserPresenceCheck(),
            defaults: defaults, alertCenter: SilentFocusAlertCenter()
        )
        await old.createVault()
        let code = try XCTUnwrap(old.pendingRecoveryCode)
        _ = await old.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        _ = try await old.client.addTask(TaskDraft(title: "Made before iCloud"))
        old.lock()

        let upgraded = AppState(
            location: LibraryLocation(path: h.path("old")), libraryKeys: h.libraryKeys("old"),
            keyStore: keys, presence: FixedUserPresenceCheck(),
            defaults: defaults, alertCenter: SilentFocusAlertCenter(),
            syncDatabase: h.database, syncDebounce: .seconds(600)
        )
        await upgraded.unlock()
        XCTAssertEqual(upgraded.phase, .unlocked)
        await upgraded.sync?.waitUntilIdle()
        await upgraded.sync?.syncNow()
        XCTAssertNil(upgraded.sync?.lastError)
        XCTAssertEqual(upgraded.iCloudRecoveryReady, false, "no code known yet")

        // A second device with the synced key can join already.
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keys, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await b.checkICloud()
        await b.joinICloudVault()
        let onB = try await h.titles(b)
        XCTAssertEqual(onB, ["Made before iCloud"])

        // The owner enters the code once; then a fresh device recovers.
        let wrongState = h.makeState("w")
        await wrongState.createVault(confirmed: true)
        let wrong = try XCTUnwrap(wrongState.pendingRecoveryCode)
        let rejected = await upgraded.setUpICloudRecovery(code: wrong)
        XCTAssertFalse(rejected)
        let accepted = await upgraded.setUpICloudRecovery(code: code)
        XCTAssertTrue(accepted)
        XCTAssertEqual(upgraded.iCloudRecoveryReady, true)
        let c = h.makeState("c")
        await c.checkICloud()
        await c.recoverFromICloud(code: code)
        XCTAssertEqual(c.phase, .unlocked)
    }

    // MARK: - D4

    /// A device whose own vault predates the one in iCloud.
    private func conflictingDevice() async throws -> (AppState, InMemoryVaultKeyStore) {
        let keys = InMemoryVaultKeyStore()
        let defaults = UserDefaults(suiteName: "brega-d4-\(UUID().uuidString)")!
        let local = AppState(
            location: LibraryLocation(path: h.path("d")), libraryKeys: h.libraryKeys("d"),
            keyStore: keys, presence: FixedUserPresenceCheck(),
            defaults: defaults, alertCenter: SilentFocusAlertCenter(),
            syncDatabase: h.database, syncDebounce: .seconds(600)
        )
        await local.createVault(confirmed: true)
        let code = try XCTUnwrap(local.pendingRecoveryCode)
        _ = await local.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        _ = try await local.client.addTask(TaskDraft(title: "Only on D"))
        await local.sync?.waitUntilIdle()
        await local.sync?.syncNow()
        return (local, keys)
    }

    func testADifferentVaultInICloudIsNeverMergedOrReplacedSilently() async throws {
        let (_, keysA, _) = try await deviceA()
        let (d, keysD) = try await conflictingDevice()
        XCTAssertEqual(d.sync?.status, .paused(.otherVault))
        XCTAssertNotNil(d.vaultConflict)
        let onD = try await h.titles(d)
        XCTAssertEqual(onD, ["Only on D"], "nothing from the other vault")

        // Replacing needs a saved backup first.
        try h.syncKeychain(from: keysA, to: keysD)
        await d.useICloudVault(code: nil)
        let stillD = try await h.titles(d)
        XCTAssertEqual(stillD, ["Only on D"])

        let made = await d.makeBackup()
        let backup = try XCTUnwrap(made)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        d.backupSaved(backup, saved: true)
        await d.useICloudVault(code: nil)
        XCTAssertEqual(d.phase, .unlocked)
        XCTAssertNil(d.vaultConflict)
        XCTAssertEqual(h.libraryKeys("d").libraries()?.count, 2, "the replaced library is kept until the erase")
        let replaced = try await h.titles(d)
        XCTAssertEqual(replaced, ["Book flights", "Plan trip"])
        await d.sync?.syncNow()
        XCTAssertNil(d.sync?.lastError)
    }

    func testKeepingTheLocalVaultStopsSync() async throws {
        _ = try await deviceA()
        let (d, _) = try await conflictingDevice()
        let saves = await h.database.saves
        d.keepLocalVault()
        XCTAssertEqual(d.sync?.status, .paused(.localOnly))
        XCTAssertNil(d.vaultConflict)
        _ = try await d.client.addTask(TaskDraft(title: "Still local"))
        d.dataDidChange()
        await d.sync?.syncNow()
        let after = await h.database.saves
        XCTAssertEqual(after, saves, "nothing uploaded")
    }

    func testAnotherICloudAccountPausesSync() async throws {
        let (a, _, _) = try await deviceA()
        await h.database.setAccount("account-2")
        _ = try await a.client.addTask(TaskDraft(title: "Not for this account"))
        let saves = await h.database.saves
        await a.sync?.syncNow()
        XCTAssertEqual(a.sync?.status, .paused(.differentAccount))
        let after = await h.database.saves
        XCTAssertEqual(after, saves)
    }
}

#endif
