import Foundation
import BregaSwift

@testable import Brega

/// A new library at `path` with its own new key, open: what tests that only
/// need a workspace used to get from a v3 vault.
func createTestLibrary(
    path: String,
    deviceLabel: String = "test"
) async throws -> (workspace: BregaWorkspace, vaultKey: Data, recoveryCode: String, key: Data) {
    let key = try await BregaWorkspace.newLibraryKey()
    let created = try await BregaWorkspace.createLibrary(folder: path, key: key, deviceLabel: deviceLabel)
    return (created.workspace, created.vaultKey, created.recoveryCode, key)
}

extension LibraryLocation {
    /// A location rooted at `path`, as tests name their device folders.
    init(path: String) {
        self.init(root: URL(fileURLWithPath: path, isDirectory: true))
    }
}
