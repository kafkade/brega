import Foundation
import KafkadeKeychain
import XCTest

@testable import Brega

/// The real Keychain stores, without prompts. They need a build signed with a
/// development team and iCloud Keychain; skipped otherwise (e.g. CI).
final class KeychainVaultKeyStoreTests: XCTestCase {
    func testStoresTheSyncedVaultKeyAndReportsItWithoutPrompting() throws {
        let store = KeychainVaultKeyStore(service: "com.kafkade.brega.tests.\(UUID().uuidString)")
        let id = UUID().uuidString
        defer { store.delete(vaultId: id) }
        let key = Data((0..<32).map { UInt8($0) })

        guard store.save(key, vaultId: id) else {
            throw XCTSkip("iCloud Keychain unavailable to this build (unsigned, or signed out)")
        }
        XCTAssertTrue(store.hasSyncedKey(vaultId: id), "detected without a prompt")
        XCTAssertFalse(store.hasSyncedKey(vaultId: UUID().uuidString), "scoped to the vault")
        XCTAssertEqual(try store.loadSyncedKey(vaultId: id), key)
        store.delete(vaultId: id)
        XCTAssertFalse(store.hasSyncedKey(vaultId: id))
    }

    func testTheLibraryKeyIsFoundAndListedWithoutPrompting() throws {
        let keys = LibraryKeyStore.system()
        guard keys.canKeepKeys else { throw XCTSkip("unsigned build: no Keychain access group") }
        let id = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        defer { keys.delete(id) }
        do {
            try keys.save(Data(repeating: 9, count: 32), for: id)
        } catch LibraryKeyError.passcodeNotSet {
            throw XCTSkip("no device passcode")
        }
        XCTAssertEqual(keys.exists(id), .exists, "an item behind Face ID exists without a prompt")
        XCTAssertTrue(keys.libraries()?.contains(id) == true)
        XCTAssertThrowsError(try keys.save(Data(repeating: 1, count: 32), for: id), "never replaced")
        keys.delete(id)
        XCTAssertEqual(keys.exists(id), .missing)
    }
}
