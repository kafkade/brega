import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Onboarding, unlock, and recovery flow (#235, R-01) against the real Rust
/// core, with an in-memory key store in place of the Keychain.
@MainActor
final class UnlockFlowTests: XCTestCase {
    private var dir: URL!
    private var path: String!
    private var store: InMemoryVaultKeyStore!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-flow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("v.bregavault").path
        store = InMemoryVaultKeyStore()
        defaults = UserDefaults(suiteName: "brega-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeState(presence: VaultKeyError? = nil) -> AppState {
        AppState(
            vaultPath: path, keyStore: store,
            presence: FixedUserPresenceCheck(result: presence), defaults: defaults
        )
    }

    private func vaultId() throws -> String {
        try vaultInfo(path: path).vaultId
    }

    /// Create a vault and confirm its code; returns the code.
    private func createAndConfirm(_ state: AppState) async throws -> String {
        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode)
        let ok = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        XCTAssertTrue(ok)
        return code
    }

    func testFirstLaunchShowsCodeOnceAndNeedsConfirmation() async throws {
        let state = makeState()
        XCTAssertEqual(state.phase, .welcome)

        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode)
        XCTAssertEqual(code.count, 30)
        let id = try XCTUnwrap(state.vaultId)
        XCTAssertTrue(store.hasDeviceKey(vaultId: id) && store.hasSyncedKey(vaultId: id))
        XCTAssertNotEqual(state.phase, .unlocked, "no access before confirming")

        let wrong = await state.confirmRecoveryCode(typed: "000000")
        XCTAssertFalse(wrong)
        XCTAssertNotNil(state.pendingRecoveryCode)

        let ok = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code).lowercased())
        XCTAssertTrue(ok)
        XCTAssertNil(state.pendingRecoveryCode)
        XCTAssertEqual(state.phase, .unlocked)
        _ = try await state.client.addTask(TaskDraft(title: "first"))
    }

    func testRelaunchUnlocksWithTheStoredKey() async throws {
        let first = makeState()
        _ = try await createAndConfirm(first)
        _ = try await first.client.addTask(TaskDraft(title: "kept"))
        first.lock()

        let relaunch = makeState()
        XCTAssertEqual(relaunch.phase, .locked)
        await relaunch.unlock()
        XCTAssertEqual(relaunch.phase, .unlocked)
        XCTAssertNil(relaunch.pendingRecoveryCode)
        let tasks = try await relaunch.client.listTasks(filter: .inbox)
        XCTAssertTrue(tasks.contains { $0.title == "kept" })
    }

    func testCancelledOrFailedBiometricsLeaveTheVaultLocked() async throws {
        _ = try await createAndConfirm(makeState())

        store.promptResult = .cancelled
        let cancelled = makeState()
        await cancelled.unlock()
        XCTAssertEqual(cancelled.phase, .locked)
        XCTAssertNil(cancelled.errorMessage, "cancelling isn't an error")
        XCTAssertTrue(cancelled.client is LockedCoreClient)

        store.promptResult = .authenticationFailed
        let failed = makeState()
        await failed.unlock()
        XCTAssertEqual(failed.phase, .locked)
        XCTAssertNotNil(failed.errorMessage)
        XCTAssertTrue(failed.client is LockedCoreClient)
    }

    func testSyncedKeyNeedsUserPresenceAndRestoresTheDeviceCopy() async throws {
        _ = try await createAndConfirm(makeState())
        store.dropDeviceCopy(vaultId: try vaultId())

        let denied = makeState(presence: .cancelled)
        XCTAssertEqual(denied.phase, .locked)
        await denied.unlock()
        XCTAssertEqual(denied.phase, .locked)
        XCTAssertFalse(store.hasDeviceKey(vaultId: try vaultId()))

        let allowed = makeState()
        await allowed.unlock()
        XCTAssertEqual(allowed.phase, .unlocked)
        XCTAssertTrue(store.hasDeviceKey(vaultId: try vaultId()), "device copy re-created")
    }

    func testWithoutAKeyTheRecoveryCodeOpensTheVault() async throws {
        let code = try await createAndConfirm(makeState())
        store.delete(vaultId: try vaultId())

        let state = makeState()
        XCTAssertEqual(state.phase, .recover)
        await state.recover(code: "AAAAA-AAAAA-AAAAA-AAAAA-AAAAAA")
        XCTAssertEqual(state.phase, .recover)
        XCTAssertNotNil(state.errorMessage)

        await state.recover(code: code.lowercased())
        XCTAssertEqual(state.phase, .unlocked)
        XCTAssertTrue(store.hasDeviceKey(vaultId: try vaultId()))
    }

    func testQuittingBeforeConfirmingIssuesANewCode() async throws {
        let first = makeState()
        await first.createVault()
        let unconfirmed = try XCTUnwrap(first.pendingRecoveryCode)

        let relaunch = makeState()
        await relaunch.unlock()
        let fresh = try XCTUnwrap(relaunch.pendingRecoveryCode)
        XCTAssertNotEqual(fresh, unconfirmed)
        XCTAssertNotEqual(relaunch.phase, .unlocked)
        _ = await relaunch.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: fresh))
        XCTAssertEqual(relaunch.phase, .unlocked)

        relaunch.lock()
        store.delete(vaultId: try vaultId())
        let old = makeState()
        await old.recover(code: unconfirmed)
        XCTAssertEqual(old.phase, .recover, "the code that was never confirmed is retired")
    }

    func testResetRecoveryCodeRetiresTheOldOne() async throws {
        let state = makeState()
        let old = try await createAndConfirm(state)
        await state.resetRecoveryCode()
        let new = try XCTUnwrap(state.pendingRecoveryCode)
        XCTAssertNotEqual(new, old)
        _ = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: new))
        XCTAssertEqual(state.phase, .unlocked)
        state.lock()

        store.delete(vaultId: try vaultId())
        let other = makeState()
        await other.recover(code: old)
        XCTAssertEqual(other.phase, .recover)
        await other.recover(code: new)
        XCTAssertEqual(other.phase, .unlocked)
    }

    /// Spec 002 (FR-005, FR-006, SC-003): the app holds a code only while it
    /// is shown and never writes it down. A fresh code after an unconfirmed
    /// one is covered by `testQuittingBeforeConfirmingIssuesANewCode` and
    /// `testRecoveringWhileACodeIsUnconfirmedIssuesANewOne`.
    func testTheCodeIsReleasedAndNeverWrittenDown() async throws {
        let state = makeState()
        let first = try await createAndConfirm(state)
        XCTAssertNil(state.pendingRecoveryCode, "released once confirmed")

        await state.resetRecoveryCode()
        let second = try XCTUnwrap(state.pendingRecoveryCode)
        state.lock()
        XCTAssertNil(state.pendingRecoveryCode, "released when the vault locks")

        let needles = [first, second].flatMap { [$0, $0.replacingOccurrences(of: "-", with: "")] }
            .map { Data($0.utf8) }
        func holdsACode(_ data: Data) -> Bool {
            needles.contains { data.range(of: $0) != nil }
        }

        var searched = 0
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = files?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            searched += 1
            XCTAssertFalse(holdsACode(try Data(contentsOf: url)), "\(url.lastPathComponent) holds a code")
        }
        XCTAssertGreaterThan(searched, 0, "the vault's files were searched")

        for (key, value) in defaults.dictionaryRepresentation() {
            let bytes = (value as? Data) ?? Data(String(describing: value).utf8)
            XCTAssertFalse(holdsACode(bytes), "the preference \(key) holds a code")
        }
    }

    func testLockReturnsToTheLockScreenWithoutAutoPrompt() async throws {
        let state = makeState()
        _ = try await createAndConfirm(state)
        state.lock()
        XCTAssertEqual(state.phase, .locked)
        XCTAssertTrue(state.didExplicitlyLock)
        XCTAssertTrue(state.client is LockedCoreClient)
    }

    func testUnsignedBuildStillShowsTheCodeAndWarns() async throws {
        let failing = FailingKeyStore()
        let state = AppState(
            vaultPath: path, keyStore: failing,
            presence: FixedUserPresenceCheck(), defaults: defaults
        )
        await state.createVault()
        XCTAssertNotNil(state.pendingRecoveryCode)
        XCTAssertTrue(state.keyNotStored)
    }

    func testAFailedOpenKeepsStoredKeysUntilARecoveryCodeWorks() async throws {
        let code = try await createAndConfirm(makeState())
        let id = try vaultId()
        let good = try store.loadSyncedKey(vaultId: id)
        store.setDeviceKey(Data(repeating: 7, count: 32), vaultId: id)

        let state = makeState()
        await state.unlock()
        XCTAssertEqual(state.phase, .recover)
        XCTAssertTrue(store.hasDeviceKey(vaultId: id), "not deleted on a failed open")
        XCTAssertEqual(try store.loadSyncedKey(vaultId: id), good, "iCloud copy untouched")

        await state.recover(code: code)
        XCTAssertEqual(state.phase, .unlocked)
        XCTAssertEqual(try store.loadDeviceKey(vaultId: id, reason: ""), good)
    }

    func testCreatingAnotherVaultDoesNotReplaceTheFirstVaultsKey() async throws {
        _ = try await createAndConfirm(makeState())
        let first = try vaultId()

        let otherPath = dir.appendingPathComponent("other.bregavault").path
        let other = AppState(
            vaultPath: otherPath, keyStore: store,
            presence: FixedUserPresenceCheck(), defaults: defaults
        )
        await other.createVault()
        let second = try XCTUnwrap(other.vaultId)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.syncedVaultIds, [first, second])
    }

    func testASecondDeviceUnlockingWithTheSyncedKeyKeepsTheSavedCode() async throws {
        let code = try await createAndConfirm(makeState())
        let id = try vaultId()
        // Second device: same vault and iCloud key, its own settings, no
        // device copy yet.
        store.dropDeviceCopy(vaultId: id)
        let device2 = AppState(
            vaultPath: path, keyStore: store, presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-tests-\(UUID().uuidString)")!
        )
        await device2.unlock()
        XCTAssertEqual(device2.phase, .unlocked)
        XCTAssertNil(device2.pendingRecoveryCode, "no new code on the second device")
        device2.lock()

        store.delete(vaultId: id)
        let check = makeState()
        await check.recover(code: code)
        XCTAssertEqual(check.phase, .unlocked, "the saved code still works")
    }

    func testRecoveringWhileACodeIsUnconfirmedIssuesANewOne() async throws {
        let first = makeState()
        await first.createVault()
        let unconfirmed = try XCTUnwrap(first.pendingRecoveryCode)

        let relaunch = makeState()
        await relaunch.recover(code: unconfirmed)
        let fresh = try XCTUnwrap(relaunch.pendingRecoveryCode)
        XCTAssertNotEqual(fresh, unconfirmed)
        XCTAssertNotEqual(relaunch.phase, .unlocked)
    }

    func testWithoutAStoredKeyTheCodeIsNeverRotated() async throws {
        let keyless = FailingKeyStore()
        let first = AppState(
            vaultPath: path, keyStore: keyless,
            presence: FixedUserPresenceCheck(), defaults: defaults
        )
        await first.createVault()
        let code = try XCTUnwrap(first.pendingRecoveryCode)

        // Quit before confirming; reopen with the code.
        let relaunch = AppState(
            vaultPath: path, keyStore: keyless,
            presence: FixedUserPresenceCheck(), defaults: defaults
        )
        XCTAssertEqual(relaunch.phase, .recover)
        await relaunch.recover(code: code)
        XCTAssertEqual(relaunch.phase, .unlocked)
        XCTAssertNil(relaunch.pendingRecoveryCode, "not rotated without a stored key")
        XCTAssertFalse(relaunch.hasStoredKey)
        await relaunch.resetRecoveryCode()
        XCTAssertNil(relaunch.pendingRecoveryCode, "reset refused without a stored key")
    }
}

final class RecoveryCodeConfirmationTests: XCTestCase {
    func testMatchesTheLastGroupWithForgivingSpelling() {
        let code = "ABCDE-FGHJK-MNPQR-STVWX-Y01Z2O"
        XCTAssertEqual(RecoveryCodeConfirmation.expectedGroup(of: code), "Y01Z2O")
        XCTAssertTrue(RecoveryCodeConfirmation.matches(code: code, typed: "y0lz20"))
        XCTAssertTrue(RecoveryCodeConfirmation.matches(code: code, typed: " Y01 Z2O "))
        XCTAssertFalse(RecoveryCodeConfirmation.matches(code: code, typed: "Y01Z2"))
        XCTAssertFalse(RecoveryCodeConfirmation.matches(code: code, typed: "STVWX"))
        XCTAssertFalse(RecoveryCodeConfirmation.matches(code: code, typed: ""))
    }
}

/// A key store that refuses every write, like an unsigned build.
private struct FailingKeyStore: VaultKeyStore {
    func save(_ key: Data, vaultId: String) throws -> Bool { throw VaultKeyError.unavailable(-34018) }
    func saveDeviceCopy(_ key: Data, vaultId: String) throws { throw VaultKeyError.unavailable(-34018) }
    func hasDeviceKey(vaultId: String) -> Bool { false }
    func hasSyncedKey(vaultId: String) -> Bool { false }
    func loadDeviceKey(vaultId: String, reason: String) throws -> Data { throw VaultKeyError.notFound }
    func loadSyncedKey(vaultId: String) throws -> Data { throw VaultKeyError.notFound }
    func delete(vaultId: String) {}
    func listSyncedVaultIds() -> [String] { [] }
}
