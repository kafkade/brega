import Foundation

/// Where the app keeps its vault: `Application Support/brega/brega.bregavault`
/// inside the app's container (sandboxed) or the user's Library (macOS,
/// unsandboxed). A vault is a package directory (format v3).
enum VaultLocation {

    /// Absolute path to the vault package.
    static func vaultPath() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("brega", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("brega.bregavault", isDirectory: true).path
    }
}
