import Foundation
import KafkadeProtection

/// Where the app keeps this device's library (spec 003, data-model.md):
///
/// ```text
/// Application Support/brega/
/// ├── current-library            the library id, 32 hex characters
/// └── libraries/<library id>/    one folder per library (library.db and the
///                                shared store's files), protected and out
///                                of device backups
/// ```
///
/// A vault package from an earlier build, `brega.bregavault`, may sit beside
/// them; it's refused, never opened (D1).
///
/// When the app only hosts unit tests, everything is in a temporary folder
/// instead: on the Mac the default location is the owner's real library.
struct LibraryLocation: Sendable {
    /// `Application Support/brega`.
    let root: URL

    init(root: URL = LibraryLocation.directory()) {
        self.root = root
    }

    /// The folder that holds the library. Not limited to debug builds: the
    /// timing tests run in Release (`AGENTS.md`, N-07). XCTest sets the
    /// variable in the app it injects tests into, never in an app the owner
    /// opens.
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

    /// The folders of every library.
    var libraries: URL { root.appendingPathComponent("libraries", isDirectory: true) }

    /// The library `id`'s folder.
    func folder(for id: Data) -> URL {
        libraries.appendingPathComponent(Self.hex(id), isDirectory: true)
    }

    /// An earlier build's vault package.
    var earlierBuildPackage: URL { root.appendingPathComponent("brega.bregavault", isDirectory: true) }

    private var pointer: URL { root.appendingPathComponent("current-library") }

    /// The current library's id, from the pointer; `nil` without one (or with
    /// one that isn't a library id).
    func currentLibrary() -> Data? {
        guard let text = try? String(contentsOf: pointer, encoding: .utf8) else { return nil }
        return Self.id(hex: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Point at library `id`: written only after it was created, joined or
    /// restored, in one step.
    func setCurrentLibrary(_ id: Data) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(Self.hex(id).utf8).write(to: pointer, options: .atomic)
    }

    /// Forget the pointer (its library's folder has none of a library's files).
    func clearCurrentLibrary() {
        try? FileManager.default.removeItem(at: pointer)
    }

    /// Keep `folder` from being read before the device's first unlock (iPhone)
    /// and out of device backups (both; D2). Returns whether both held.
    @discardableResult
    func protect(_ folder: URL, with protector: FileProtector = FileProtector()) -> Bool {
        let protected = protector.protect(folder, with: .completeUntilFirstUserAuthentication)
        let excluded = protector.excludeFromBackup(folder)
        return (protected == .applied || protected == .notSupported) && excluded == .applied
    }

    static func hex(_ id: Data) -> String {
        id.map { String(format: "%02x", $0) }.joined()
    }

    /// 32 hex characters as a 16-byte id.
    static func id(hex: String) -> Data? {
        guard hex.count == 32 else { return nil }
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
