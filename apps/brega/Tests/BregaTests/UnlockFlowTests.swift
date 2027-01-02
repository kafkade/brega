import CryptoKit
import Foundation
import KafkadeKeychain
import KafkadeProtection
import KafkadeTestSupport
import XCTest

@testable import Brega
import BregaSwift

/// Onboarding, unlock, and the library that can't be opened (#235, R-01,
/// spec 003) against the real Rust core, with `KafkadeTestSupport`'s
/// Keychain double in place of the Keychain.
@MainActor
final class UnlockFlowTests: XCTestCase {
    private var dir: URL!
    private var keychain: KeychainDouble!
    private var keys: LibraryKeyStore!
    private var store: InMemoryVaultKeyStore!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-flow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        keychain = KeychainDouble()
        keys = LibraryKeyStore(keychain: keychain, accessGroup: "TESTTEAMID.com.kafkade.brega")
        store = InMemoryVaultKeyStore()
        defaults = UserDefaults(suiteName: "brega-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var location: LibraryLocation { LibraryLocation(root: dir) }

    private func makeState(presence: VaultKeyError? = nil, keys: LibraryKeyStore? = nil) -> AppState {
        AppState(
            location: location, libraryKeys: keys ?? self.keys, keyStore: store,
            presence: FixedUserPresenceCheck(result: presence), defaults: defaults
        )
    }

    /// Create a library and confirm its code; returns the code.
    @discardableResult
    private func createAndConfirm(_ state: AppState) async throws -> String {
        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode, state.errorMessage ?? "")
        let ok = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        XCTAssertTrue(ok)
        return code
    }

    private func libraryId() throws -> Data {
        try XCTUnwrap(location.currentLibrary())
    }

    private func key() throws -> Data {
        guard case .found(let key) = keys.read(try libraryId(), prompt: nil) else {
            throw XCTSkip("no key")
        }
        return key
    }

    /// Every file under the root by path, with a hash of its bytes.
    private func snapshot() throws -> [String: Data] {
        var files: [String: Data] = [:]
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = all?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            files[url.path] = Data(SHA256.hash(data: try Data(contentsOf: url)))
        }
        return files
    }

    /// Whether `code` is the library's current recovery code.
    private func codeOpensTheVault(_ code: String) async throws -> Bool {
        let ws = try await BregaWorkspace.openLibrary(folder: location.folder(for: try libraryId()).path, key: key())
        defer { Task { try? await ws.lock() } }
        do {
            _ = try await ws.sealICloudHeaders(recoveryCode: code)
            return true
        } catch BregaError.InvalidCredentials {
            return false
        }
    }

    // MARK: - Create and unlock (User Story 1)

    func testFirstLaunchShowsCodeOnceAndNeedsConfirmation() async throws {
        let state = makeState()
        XCTAssertEqual(state.phase, .welcome)

        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode)
        XCTAssertEqual(code.count, 30)
        let id = try libraryId()
        XCTAssertEqual(keys.exists(id), .exists, "the library key is in the Keychain")
        XCTAssertEqual(try key().count, 32)
        let vault = try XCTUnwrap(state.vaultId)
        XCTAssertTrue(store.hasSyncedKey(vaultId: vault), "the vault key is kept for joining")
        XCTAssertNotEqual(try store.loadSyncedKey(vaultId: vault), try key(), "two different keys")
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
        try await createAndConfirm(first)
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

    func testTheLibraryKeyIsThisDeviceOnlyAndNeedsUserPresence() throws {
        let item = try XCTUnwrap(keys.item(for: Data(repeating: 1, count: 16)))
        XCTAssertEqual(item.service, "com.kafkade.brega")
        XCTAssertEqual(item.name, "database." + String(repeating: "01", count: 16))
        // Both availabilities are "this device only": never synced or restored elsewhere.
        XCTAssertEqual(item.availability, .whileUnlocked)
        XCTAssertEqual(item.faceID, .userPresence)
        XCTAssertEqual(LibraryKeyStore.system().item(for: Data(repeating: 1, count: 16))?.faceID, .userPresence)
    }

    func testCancelledOrFailedFaceIDLeaveTheLibraryLocked() async throws {
        try await createAndConfirm(makeState())

        keychain.failNextRead(with: .cancelled)
        let cancelled = makeState()
        await cancelled.unlock()
        XCTAssertEqual(cancelled.phase, .locked)
        XCTAssertNil(cancelled.errorMessage, "cancelling isn't an error")
        XCTAssertTrue(cancelled.client is LockedCoreClient)

        keychain.failNextRead(with: .authenticationFailed)
        let failed = makeState()
        await failed.unlock()
        XCTAssertEqual(failed.phase, .locked)
        XCTAssertNotNil(failed.errorMessage)
        XCTAssertTrue(failed.client is LockedCoreClient)

        keychain.failNextRead(with: .notAvailableNow)
        let early = makeState()
        await early.unlock()
        XCTAssertEqual(early.phase, .locked, "a locked device isn't a missing key")
        XCTAssertNotNil(early.errorMessage)
    }

    func testTheLibraryFolderIsLeftOutOfDeviceBackups() async throws {
        try await createAndConfirm(makeState())
        let folder = location.folder(for: try libraryId())
        guard case .inspected(let items) = FileProtector().inspect(folder) else {
            return XCTFail("the folder can't be read")
        }
        XCTAssertFalse(items.isEmpty)
        XCTAssertTrue(items.values.allSatisfy(\.excludedFromBackup), "D2")
    }

    func testLockReturnsToTheLockScreenWithoutAutoPrompt() async throws {
        let state = makeState()
        try await createAndConfirm(state)
        state.lock()
        XCTAssertEqual(state.phase, .locked)
        XCTAssertTrue(state.didExplicitlyLock)
        XCTAssertTrue(state.client is LockedCoreClient)
    }

    func testAnUnsignedBuildSaysItCantKeepKeys() {
        let unsigned = LibraryKeyStore(keychain: keychain, accessGroup: "com.kafkade.brega")
        XCTAssertFalse(unsigned.canKeepKeys)
        XCTAssertEqual(makeState(keys: unsigned).phase, .keysUnavailable)
    }

    // MARK: - Recovery code

    func testQuittingBeforeConfirmingIssuesANewCode() async throws {
        let first = makeState()
        await first.createVault()
        let unconfirmed = try XCTUnwrap(first.pendingRecoveryCode)
        first.lock() // as quitting does: the library lets go of its lease

        let relaunch = makeState()
        await relaunch.unlock()
        let fresh = try XCTUnwrap(relaunch.pendingRecoveryCode)
        XCTAssertNotEqual(fresh, unconfirmed)
        XCTAssertNotEqual(relaunch.phase, .unlocked)
        _ = await relaunch.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: fresh))
        XCTAssertEqual(relaunch.phase, .unlocked)
        relaunch.lock()

        let retired = try await codeOpensTheVault(unconfirmed)
        XCTAssertFalse(retired, "the code that was never confirmed is retired")
        let current = try await codeOpensTheVault(fresh)
        XCTAssertTrue(current)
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

        let oldWorks = try await codeOpensTheVault(old)
        XCTAssertFalse(oldWorks)
        let newWorks = try await codeOpensTheVault(new)
        XCTAssertTrue(newWorks)
    }

    /// Spec 002 (FR-005, FR-006, SC-003): the app holds a code only while it
    /// is shown and never writes it down.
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
        XCTAssertGreaterThan(searched, 0, "the library's files were searched")

        for (key, value) in defaults.dictionaryRepresentation() {
            let bytes = (value as? Data) ?? Data(String(describing: value).utf8)
            XCTAssertFalse(holdsACode(bytes), "the preference \(key) holds a code")
        }
    }

    // MARK: - A library that can't be opened (User Stories 2 and 3)

    func testAMissingKeyWaitsAndChangesNothing() async throws {
        try await createAndConfirm(makeState())
        let id = try libraryId()
        let key = try key()
        keys.delete(id)
        let before = try snapshot()

        let state = makeState()
        XCTAssertEqual(state.phase, .waitingForKey)
        await state.unlock()
        state.tryAgain()
        XCTAssertEqual(state.phase, .waitingForKey)
        XCTAssertEqual(try snapshot(), before, "no file changed")
        XCTAssertEqual(location.currentLibrary(), id, "the pointer is kept")

        // The key comes back: trying again unlocks as before.
        try keys.save(key, for: id)
        state.tryAgain()
        XCTAssertEqual(state.phase, .locked)
        await state.unlock()
        XCTAssertEqual(state.phase, .unlocked)
    }

    func testAnotherKeyIsRefusedAndNothingChanges() async throws {
        try await createAndConfirm(makeState())
        let id = try libraryId()
        _ = keychain.save(
            Data(repeating: 7, count: 32), as: try XCTUnwrap(keys.item(for: id)), replacing: true
        )
        let before = try snapshot()

        let state = makeState()
        await state.unlock()
        XCTAssertEqual(state.phase, .refused(.wrongKey))
        XCTAssertEqual(try snapshot(), before, "no file changed")
        XCTAssertEqual(keys.exists(id), .exists, "the key is kept")
        XCTAssertEqual(location.currentLibrary(), id, "the pointer is kept")

        state.refreshPhase()
        XCTAssertEqual(state.phase, .refused(.wrongKey), "a refusal stays until trying again")
        state.tryAgain()
        XCTAssertEqual(state.phase, .locked)
    }

    func testADamagedLibraryIsRefusedAndNothingChanges() async throws {
        try await createAndConfirm(makeState())
        let db = location.folder(for: try libraryId()).appendingPathComponent("library.db")
        var bytes = try Data(contentsOf: db)
        for index in 100..<600 { bytes[index] ^= 0xff }
        try bytes.write(to: db)
        let before = try snapshot()

        let state = makeState()
        await state.unlock()
        XCTAssertEqual(state.phase, .refused(.damaged))
        XCTAssertEqual(try snapshot(), before)
    }

    func testALibraryInUseIsBusy() async throws {
        let first = makeState()
        try await createAndConfirm(first)
        let before = try snapshot()
        let second = makeState()
        await second.unlock()
        XCTAssertEqual(second.phase, .refused(.busy))
        XCTAssertNil(LibraryRefusal.busy.keptNote, "busy passes on its own")
        XCTAssertEqual(try snapshot(), before)
    }

    func testAPointerToAMissingLibraryStartsAtWelcome() async throws {
        // As on a device restored from a backup without its library (D2).
        let state = makeState()
        try await createAndConfirm(state)
        state.lock()
        let id = try libraryId()
        try FileManager.default.removeItem(at: location.folder(for: id))

        let relaunch = makeState()
        XCTAssertEqual(relaunch.phase, .welcome)
        XCTAssertNil(location.currentLibrary(), "the stale pointer is removed")
        XCTAssertEqual(keys.exists(id), .exists, "the key is only removed once another library is made")

        try await createAndConfirm(relaunch)
        XCTAssertEqual(keys.exists(id), .missing, "a key without a library is forgotten then")
    }

    func testAnEarlierBuildsVaultIsRefusedAndLeftAlone() async throws {
        let old = location.earlierBuildPackage
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("header".utf8).write(to: old.appendingPathComponent("header"))
        try Data("vault".utf8).write(to: old.appendingPathComponent("vault.db"))
        store.setSyncedKey(Data(repeating: 1, count: 32), vaultId: "old")
        let before = try snapshot()

        let state = makeState()
        XCTAssertEqual(state.phase, .refused(.earlierBuild))
        state.tryAgain()
        XCTAssertEqual(state.phase, .refused(.earlierBuild))
        await state.createVault()
        XCTAssertNil(state.pendingRecoveryCode, "nothing is created beside it")
        XCTAssertEqual(try snapshot(), before, "left as it is")
        XCTAssertTrue(store.hasSyncedKey(vaultId: "old"), "its keys are kept")
    }

    // MARK: - Erase (FR-007)

    func testErasingALibraryWaitingForItsKeyStartsOverAndKeepsTheSyncedKey() async throws {
        let first = makeState()
        try await createAndConfirm(first)
        first.lock()
        let id = try libraryId()
        let vault = try XCTUnwrap(store.syncedVaultIds.first)
        keys.delete(id)

        let state = makeState()
        XCTAssertEqual(state.phase, .waitingForKey)
        XCTAssertTrue(state.canErase)
        await state.eraseLibrary()
        XCTAssertEqual(state.phase, .welcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.folder(for: id).path), "the folder is gone")
        XCTAssertNil(location.currentLibrary())
        XCTAssertEqual(keys.libraries(), [])
        XCTAssertTrue(store.hasSyncedKey(vaultId: vault), "the synced vault key stays, for joining")

        try await createAndConfirm(state)
        XCTAssertEqual(state.phase, .unlocked)
    }

    func testErasingARefusedLibraryRemovesItAndItsKey() async throws {
        let first = makeState()
        try await createAndConfirm(first)
        first.lock()
        let id = try libraryId()
        _ = keychain.save(Data(repeating: 7, count: 32), as: try XCTUnwrap(keys.item(for: id)), replacing: true)

        let state = makeState()
        await state.unlock()
        XCTAssertEqual(state.phase, .refused(.wrongKey))
        await state.eraseLibrary()
        XCTAssertEqual(state.phase, .welcome)
        XCTAssertEqual(keys.exists(id), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.folder(for: id).path))
    }

    func testABusyLibraryOffersNoErase() async throws {
        let first = makeState()
        try await createAndConfirm(first)
        let second = makeState()
        await second.unlock()
        XCTAssertEqual(second.phase, .refused(.busy))
        XCTAssertFalse(second.canErase)
        await second.eraseLibrary()
        XCTAssertEqual(second.phase, .refused(.busy), "nothing erased")
        XCTAssertNotNil(location.currentLibrary())
    }

    func testErasingAnEarlierBuildsVaultRemovesOnlyItAndItsDeviceCopies() async throws {
        let old = location.earlierBuildPackage
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("header".utf8).write(to: old.appendingPathComponent("header"))
        store.setSyncedKey(Data(repeating: 1, count: 32), vaultId: "old")
        store.setEarlierBuildDeviceCopy(vaultId: "old")

        let state = makeState()
        XCTAssertEqual(state.phase, .refused(.earlierBuild))
        XCTAssertTrue(state.canErase)
        await state.eraseLibrary()
        XCTAssertEqual(state.phase, .welcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(store.hasEarlierBuildDeviceCopies, "its device-only copies are gone")
        XCTAssertTrue(store.hasSyncedKey(vaultId: "old"), "never the synced copy")
    }

    func testAnAbandonedCreationIsCleanedUpAfterTheNextOne() async throws {
        // A creation stopped before its library appeared: a saved key and leftovers.
        let abandoned = Data(repeating: 0x3c, count: 16)
        try keys.save(Data(repeating: 5, count: 32), for: abandoned)
        let folder = location.folder(for: abandoned)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: folder.appendingPathComponent("library.db.creating-0123456789abcdef"))

        try await createAndConfirm(makeState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "its leftovers are erased")
        XCTAssertEqual(keys.exists(abandoned), .missing, "and its key deleted")
        XCTAssertEqual(keys.libraries(), [try libraryId()])
    }

    func testEveryRefusalHasItsOwnMessage() {
        let messages = Set(LibraryRefusal.allCases.map(\.message))
        XCTAssertEqual(messages.count, LibraryRefusal.allCases.count)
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
