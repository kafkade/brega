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
        let task = try await client.addTask(NewTaskInput(title: "smoke"))
        let all = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(all.contains { $0.id == task.id })
        XCTAssertFalse(created.recoveryCode.isEmpty)
    }

    func testVaultLivesInApplicationSupport() {
        let path = VaultLocation.vaultPath()
        XCTAssertTrue(path.hasSuffix("brega/brega.bregavault"))
        XCTAssertTrue(path.contains("Application Support"))
    }
}
