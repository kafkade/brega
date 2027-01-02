import Foundation
import XCTest

@testable import Brega
import BregaSwift

// The in-memory iCloud zone exists in debug builds only; Release test runs
// (the on-device timings, N-07) leave these tests out.
#if DEBUG

/// App clients sharing one fake iCloud zone (spec 001). Each device has its
/// own key store; ``syncKeychain(from:to:)`` plays iCloud Keychain.
@MainActor
final class ICloudHarness {
    let dir: URL
    let database = FakeSyncDatabase()
    /// Each device's own Keychain for library keys, kept across relaunches.
    private var libraryKeys: [String: LibraryKeyStore] = [:]

    func libraryKeys(_ name: String) -> LibraryKeyStore {
        if let keys = libraryKeys[name] { return keys }
        let keys = LibraryKeyStore.inMemory()
        libraryKeys[name] = keys
        return keys
    }

    init() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-icloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: dir)
    }

    func path(_ name: String) -> String {
        dir.appendingPathComponent("\(name).bregavault").path
    }

    func makeState(
        _ name: String,
        keyStore: InMemoryVaultKeyStore = InMemoryVaultKeyStore(),
        presence: FixedUserPresenceCheck = FixedUserPresenceCheck(),
        debounce: Duration = .seconds(600)
    ) -> AppState {
        AppState(
            location: LibraryLocation(path: path(name)),
            libraryKeys: libraryKeys(name),
            keyStore: keyStore,
            presence: presence,
            defaults: UserDefaults(suiteName: "brega-icloud-\(UUID().uuidString)") ?? .standard,
            alertCenter: SilentFocusAlertCenter(),
            syncDatabase: database,
            syncDebounce: debounce
        )
    }

    /// The first device: checks iCloud (empty), creates a vault, confirms
    /// its code, and syncs (claiming the zone). Returns the code.
    func firstDevice(_ state: AppState) async throws -> String {
        await state.checkICloud()
        XCTAssertEqual(state.iCloudCheck, .empty)
        await state.createVault()
        let code = try XCTUnwrap(state.pendingRecoveryCode)
        _ = await state.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        XCTAssertEqual(state.phase, .unlocked)
        await state.sync?.waitUntilIdle()
        await state.sync?.syncNow()
        return code
    }

    /// Copy every synced key, as iCloud Keychain would.
    func syncKeychain(from: InMemoryVaultKeyStore, to: InMemoryVaultKeyStore) throws {
        for id in from.syncedVaultIds {
            to.setSyncedKey(try from.loadSyncedKey(vaultId: id), vaultId: id)
        }
    }

    /// Sync every device until a full pass stores nothing new.
    func settle(_ states: [AppState]) async {
        for _ in 0..<4 {
            let before = await database.saves
            for s in states { await s.sync?.syncNow() }
            if await database.saves == before { return }
        }
        XCTFail("sync did not settle")
    }

    func titles(_ s: AppState) async throws -> [String] {
        try await s.client.listTasks(filter: .inbox).map(\.title).sorted()
    }
}

#endif
