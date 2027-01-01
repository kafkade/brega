import Foundation
import KafkadeKeychain

/// This device's library keys, in its Keychain (spec 003, data-model.md,
/// "Library key"): one 32-byte key per library, item `database.<library id>`,
/// service `com.kafkade.brega`, this device only, readable while it's
/// unlocked, behind Face ID, Touch ID or the passcode. Never synced, never in
/// a file or a backup.
///
/// It only keeps bytes; what a result means is ``AppState``'s decision.
struct LibraryKeyStore: Sendable {
    static let service = "com.kafkade.brega"

    let keychain: any KeychainStore
    /// The app's Keychain access group (Info.plist `BregaKeychainAccessGroup`).
    let accessGroup: String

    /// The system Keychain, in the access group the build was signed with.
    static func system(bundle: Bundle = .main) -> LibraryKeyStore {
        LibraryKeyStore(keychain: SystemKeychain(), accessGroup: accessGroup(in: bundle))
    }

    /// A Keychain that lives only as long as this launch (tests, `-uiTesting`).
    static func inMemory() -> LibraryKeyStore {
        LibraryKeyStore(keychain: MemoryKeychain(), accessGroup: "TESTTEAMID.com.kafkade.brega")
    }

    static func accessGroup(in bundle: Bundle) -> String {
        bundle.object(forInfoDictionaryKey: "BregaKeychainAccessGroup") as? String ?? ""
    }

    /// Whether the build was signed with a team, so its access group exists.
    /// Unsigned builds can't keep a library's key (research R7).
    var canKeepKeys: Bool {
        accessGroup.hasSuffix(".com.kafkade.brega") && accessGroup.count > ".com.kafkade.brega".count
    }

    /// The Keychain item for library `id`.
    func item(for id: Data) -> KeychainItem? {
        guard let library = LibraryID(bytes: id) else { return nil }
        return .databaseKey(
            library: library, service: Self.service, accessGroup: accessGroup,
            availability: .whileUnlocked, faceID: .userPresence
        )
    }

    /// Save library `id`'s new key, before the library is created. Never
    /// replaces an existing key.
    func save(_ key: Data, for id: Data) throws {
        guard let item = item(for: id) else { throw LibraryKeyError.failed(errSecParam) }
        switch keychain.save(key, as: item, replacing: false) {
        case .saved: return
        case .alreadyExists: throw LibraryKeyError.failed(errSecDuplicateItem)
        case .passcodeNotSet: throw LibraryKeyError.passcodeNotSet
        case .failed(let status): throw LibraryKeyError.failed(status)
        }
    }

    /// Read library `id`'s key; shows the Face ID, Touch ID or passcode prompt.
    func read(_ id: Data, prompt: String?) -> ReadResult {
        guard let item = item(for: id) else { return .missing }
        return keychain.read(item, prompt: prompt)
    }

    /// Whether library `id` has a key here. Never prompts.
    func exists(_ id: Data) -> ExistsResult {
        guard let item = item(for: id) else { return .missing }
        return keychain.exists(item)
    }

    /// Delete library `id`'s key.
    @discardableResult
    func delete(_ id: Data) -> Bool {
        guard let item = item(for: id) else { return false }
        return keychain.delete(item) == .deleted
    }

    /// The ids of every library with a key here; `nil` when the Keychain
    /// can't say now. Never prompts.
    func libraries() -> [Data]? {
        guard case .listed(let names) = keychain.list(service: Self.service, accessGroup: accessGroup)
        else { return nil }
        return names.compactMap { name in
            guard name.hasPrefix("database.") else { return nil }
            return LibraryLocation.id(hex: String(name.dropFirst("database.".count)))
        }
    }
}

/// Why a library key wasn't saved.
enum LibraryKeyError: LocalizedError, Equatable {
    /// Keys behind Face ID need a device passcode.
    case passcodeNotSet
    case failed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .passcodeNotSet:
            "Set a passcode for this device first: brega keeps its key behind Face ID, Touch ID or the passcode."
        case .failed(errSecMissingEntitlement):
            "This build can't keep your vault's key. Sign it with a development team."
        case .failed(let status):
            "The Keychain couldn't keep your vault's key (error \(status))."
        }
    }
}

/// A Keychain in memory, for `-uiTesting` launches and the app's tests. It
/// treats Face ID as passed.
final class MemoryKeychain: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    init() {}

    private static func key(_ item: KeychainItem) -> String {
        "\(item.service)\u{0}\(item.accessGroup)\u{0}\(item.name)"
    }

    func save(_ bytes: Data, as item: KeychainItem, replacing: Bool) -> SaveResult {
        lock.withLock {
            let key = Self.key(item)
            if items[key] != nil, !replacing { return .alreadyExists }
            items[key] = bytes
            return .saved
        }
    }

    func read(_ item: KeychainItem, prompt: String?) -> ReadResult {
        lock.withLock { items[Self.key(item)].map { .found($0) } ?? .missing }
    }

    func delete(_ item: KeychainItem) -> DeleteResult {
        lock.withLock {
            items[Self.key(item)] = nil
            return .deleted
        }
    }

    func exists(_ item: KeychainItem) -> ExistsResult {
        lock.withLock { items[Self.key(item)] == nil ? .missing : .exists }
    }

    func list(service: String, accessGroup: String) -> ListResult {
        lock.withLock {
            let prefix = "\(service)\u{0}\(accessGroup)\u{0}"
            return .listed(items.keys.filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) }.sorted())
        }
    }
}
