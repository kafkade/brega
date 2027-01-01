import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// Encrypted backup to a file and restore on a new device (#243, R-08,
/// R-09), through `AppState` against the real core.
@MainActor
final class BackupTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeState(_ name: String, keyStore: InMemoryVaultKeyStore) -> AppState {
        AppState(
            location: LibraryLocation(path: dir.appendingPathComponent("\(name).bregavault").path),
            libraryKeys: .inMemory(),
            keyStore: keyStore,
            presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-backup-\(UUID().uuidString)") ?? .standard,
            alertCenter: SilentFocusAlertCenter()
        )
    }

    /// An unlocked vault with one task, a saved backup file, its code, and
    /// its library's id.
    private func backedUpVault(keyStore: InMemoryVaultKeyStore) async throws -> (file: URL, code: String, library: Data?) {
        let old = makeState("old", keyStore: keyStore)
        await old.createVault()
        let code = try XCTUnwrap(old.pendingRecoveryCode)
        _ = await old.confirmRecoveryCode(typed: RecoveryCodeConfirmation.expectedGroup(of: code))
        _ = try await old.client.addTask(TaskDraft(title: "Kept"))

        XCTAssertNil(old.lastBackupDate)
        let made = await old.makeBackup()
        let temp = try XCTUnwrap(made)
        // What the file exporter does: save it where the user chose.
        let saved = dir.appendingPathComponent(AppState.backupFileName(for: Date()))
        try FileManager.default.copyItem(at: temp, to: saved)
        old.backupSaved(temp, saved: true)
        XCTAssertNotNil(old.lastBackupDate)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path), "temporary copy removed")
        return (saved, code, old.libraryId)
    }

    func testRestoreOnANewDeviceWithTheRecoveryCode() async throws {
        let (file, code, original) = try await backedUpVault(keyStore: InMemoryVaultKeyStore())

        // A new device: no vault, and no key in its Keychain.
        let fresh = makeState("new", keyStore: InMemoryVaultKeyStore())
        XCTAssertEqual(fresh.phase, .welcome)
        let inspected = await fresh.inspectBackup(at: file)
        let candidate = try XCTUnwrap(inspected)
        XCTAssertFalse(candidate.hasSyncedKey)
        XCTAssertNotNil(candidate.createdAt)

        await fresh.restoreBackup(candidate, code: "AAAAA-AAAAA-AAAAA-AAAAA-AAAAAA")
        XCTAssertEqual(fresh.phase, .welcome)
        XCTAssertNotNil(fresh.errorMessage, "a wrong code is refused")

        await fresh.restoreBackup(candidate, code: code)
        XCTAssertEqual(fresh.phase, .unlocked)
        XCTAssertTrue(fresh.hasStoredKey, "the key is kept for the next unlock")
        XCTAssertNotNil(fresh.libraryId)
        XCTAssertNotEqual(fresh.libraryId, original, "a new library with its own key")
        XCTAssertEqual(fresh.location.currentLibrary(), fresh.libraryId, "pointed at once restored")
        let tasks = try await fresh.client.listTasks(filter: .inbox)
        XCTAssertEqual(tasks.map(\.title), ["Kept"])
    }

    func testRestoreWithTheKeyFromICloudKeychain() async throws {
        // Both devices share iCloud Keychain.
        let keychain = InMemoryVaultKeyStore()
        let (file, _, _) = try await backedUpVault(keyStore: keychain)

        let fresh = makeState("new", keyStore: keychain)
        let inspected = await fresh.inspectBackup(at: file)
        let candidate = try XCTUnwrap(inspected)
        XCTAssertTrue(candidate.hasSyncedKey)
        await fresh.restoreBackup(candidate, code: nil)
        XCTAssertEqual(fresh.phase, .unlocked)
        let tasks = try await fresh.client.listTasks(filter: .inbox)
        XCTAssertEqual(tasks.map(\.title), ["Kept"])
    }

    func testAFileThatIsNotABackupIsRejected() async throws {
        let fresh = makeState("new", keyStore: InMemoryVaultKeyStore())
        let junk = dir.appendingPathComponent("notes.bregabak")
        try Data("hello".utf8).write(to: junk)
        let candidate = await fresh.inspectBackup(at: junk)
        XCTAssertNil(candidate)
        XCTAssertEqual(fresh.errorMessage, "That file isn't a brega backup.")
    }
}
