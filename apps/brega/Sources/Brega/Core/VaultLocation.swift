import Foundation

/// Where the app keeps its vault: `Application Support/brega/brega.bregavault`
/// inside the app's container (sandboxed) or the user's Library (macOS,
/// unsandboxed). A vault is a package directory (format v3).
///
/// When the app only hosts unit tests, the vault is in a temporary folder
/// instead: on the Mac the default location is the owner's real vault.
enum VaultLocation {

    /// Absolute path to the vault package.
    static func vaultPath() -> String {
        let base = directory()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("brega.bregavault", isDirectory: true).path
    }

    /// The folder that holds the vault. Not limited to debug builds: the timing
    /// tests run in Release (`AGENTS.md`, N-07). XCTest sets the variable in
    /// the app it injects tests into, never in an app the owner opens.
    static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if environment["XCTestConfigurationFilePath"] != nil { return testHostDirectory }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("brega", isDirectory: true)
    }

    /// One per launch, so every caller agrees on it.
    private static let testHostDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("brega-test-host-\(UUID().uuidString)", isDirectory: true)
}
