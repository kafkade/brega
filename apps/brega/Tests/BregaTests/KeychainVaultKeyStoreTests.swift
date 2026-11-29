import Foundation
import XCTest

@testable import Brega

/// The real Keychain store, without prompts. Needs a build signed with a
/// development team; skipped otherwise (e.g. CI).
final class KeychainVaultKeyStoreTests: XCTestCase {
    func testStoresTheKeyAndReportsItWithoutPrompting() throws {
        let store = KeychainVaultKeyStore(service: "com.kafkade.brega.tests.\(UUID().uuidString)")
        let id = UUID().uuidString
        defer { store.delete(vaultId: id) }
        let key = Data((0..<32).map { UInt8($0) })

        let synced: Bool
        do {
            synced = try store.save(key, vaultId: id)
        } catch VaultKeyError.unavailable, VaultKeyError.authenticationFailed,
            VaultKeyError.biometricsNotSetUp
        {
            throw XCTSkip("Keychain unavailable to this build (unsigned, no passcode, or biometrics not set up)")
        }

        XCTAssertTrue(store.hasDeviceKey(vaultId: id), "detected without a prompt")
        XCTAssertFalse(store.hasDeviceKey(vaultId: UUID().uuidString), "scoped to the vault")
        XCTAssertEqual(store.hasSyncedKey(vaultId: id), synced)
        if synced {
            XCTAssertEqual(try store.loadSyncedKey(vaultId: id), key)
        }
        store.delete(vaultId: id)
        XCTAssertFalse(store.hasDeviceKey(vaultId: id))
        XCTAssertFalse(store.hasSyncedKey(vaultId: id))
    }
}
