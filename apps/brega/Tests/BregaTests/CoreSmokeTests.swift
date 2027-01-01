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

        let created = try await createTestLibrary(path: path, deviceLabel: "test")
        let client = BregaCoreClient(workspace: created.workspace)
        let task = try await client.addTask(TaskDraft(title: "smoke"))
        let all = try await client.listTasks(filter: .inbox)
        XCTAssertTrue(all.contains { $0.id == task.id })
        XCTAssertFalse(created.recoveryCode.isEmpty)
    }

    func testLibraryLivesInApplicationSupport() {
        // As when the owner opens the app: no XCTest in the environment.
        let path = LibraryLocation.directory(environment: [:]).path
        XCTAssertTrue(path.hasSuffix("Application Support/brega"), path)
        let location = LibraryLocation(root: URL(fileURLWithPath: path))
        let id = Data(repeating: 0xab, count: 16)
        XCTAssertEqual(location.folder(for: id).lastPathComponent, String(repeating: "ab", count: 16))
        XCTAssertEqual(location.folder(for: id).deletingLastPathComponent().lastPathComponent, "libraries")
        XCTAssertEqual(LibraryLocation.id(hex: LibraryLocation.hex(id)), id)
    }

    /// The app that hosts these tests must never look at the owner's vault: on the Mac it
    /// isn't sandboxed, so the default location is the real one.
    @MainActor
    func testHostUsesATemporaryLibraryFolder() {
        let state = AppState()
        let root = state.location.root.path
        XCTAssertTrue(root.hasPrefix(FileManager.default.temporaryDirectory.path), root)
        // An unsigned test host can't keep keys; either way, no library was found.
        XCTAssertTrue([.welcome, .keysUnavailable].contains(state.phase), "found a library: \(state.phase)")
        XCTAssertEqual(LibraryLocation().root, state.location.root, "one location per launch")
    }
}
