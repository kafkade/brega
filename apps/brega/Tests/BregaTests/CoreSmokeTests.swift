import Foundation
import XCTest

@testable import Brega
import BregaSwift

/// The app links the Rust core and can round-trip data through it.
final class CoreSmokeTests: XCTestCase {
    func testCreateVaultAddAndListTaskThroughTheAppClient() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-app-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("t.bregavault").path

        let created = try await BregaWorkspace.createVault(path: path, deviceLabel: "test")
        let client = BregaCoreClient(workspace: created.workspace)
        let task = try await client.addTask(TaskDraft(title: "smoke"))
        let all = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(all.contains { $0.id == task.id })
        XCTAssertFalse(created.recoveryCode.isEmpty)
    }

    func testVaultLivesInApplicationSupport() {
        // As when the owner opens the app: no XCTest in the environment.
        let path = VaultLocation.directory(environment: [:]).path
        XCTAssertTrue(path.hasSuffix("Application Support/brega"), path)
    }

    /// The app that hosts these tests must never look at the owner's vault: on the Mac it
    /// isn't sandboxed, so the default location is the real one.
    @MainActor
    func testHostUsesATemporaryVault() {
        let state = AppState()
        XCTAssertTrue(state.vaultPath.hasPrefix(FileManager.default.temporaryDirectory.path), state.vaultPath)
        XCTAssertEqual(state.phase, .welcome, "found a vault")
        XCTAssertEqual(VaultLocation.vaultPath(), state.vaultPath, "one location per launch")
    }
}
