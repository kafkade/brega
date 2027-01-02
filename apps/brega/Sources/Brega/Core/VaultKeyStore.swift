import Foundation
import LocalAuthentication
import Security

/// Where the app keeps the vault key for joining from iCloud (ADR-024): an
/// **iCloud-synced** copy, readable without a prompt by this app on the
/// owner's other devices, so a new device can join without the recovery
/// code. The app asks for user presence before using it.
///
/// It doesn't open this device's library: that has its own key
/// (``LibraryKeyStore``, spec 003). It stays until sync moves to the shared
/// format (kafkade-core Phase 3).
protocol VaultKeyStore: Sendable {
    /// Store the synced copy of `vaultId`'s key, replacing an existing one.
    /// Returns whether it was stored (needs iCloud Keychain and a signed
    /// build).
    @discardableResult
    func save(_ key: Data, vaultId: String) -> Bool
    /// Whether a synced copy exists. Never prompts.
    func hasSyncedKey(vaultId: String) -> Bool
    /// Read the synced copy (no prompt; ask for user presence first).
    func loadSyncedKey(vaultId: String) throws -> Data
    /// Remove the synced copy of `vaultId`'s key.
    func delete(vaultId: String)
    /// Vault ids with a synced copy (from iCloud Keychain). Never prompts.
    func listSyncedVaultIds() -> [String]
    /// Delete every device-only copy (`device:*`) an earlier build kept,
    /// found by listing them; never a synced copy (spec 003, D1).
    func deleteEarlierBuildDeviceCopies()
}

/// Why reading or writing the vault key failed.
enum VaultKeyError: LocalizedError, Equatable {
    case notFound
    case cancelled
    case authenticationFailed
    /// The device has Face ID / Touch ID but it isn't set up (or is locked
    /// out); the key isn't stored with a weaker policy instead.
    case biometricsNotSetUp
    /// The Keychain refused the operation, e.g. an unsigned build.
    case unavailable(OSStatus)
    case unexpected(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notFound:
            "No vault key on this device."
        case .cancelled:
            "Unlock was cancelled."
        case .authenticationFailed:
            "Authentication failed."
        case .biometricsNotSetUp:
            "Set up \(BiometricService.hardwareType().label) in Settings to protect your vault key on this device."
        case .unavailable:
            "The Keychain isn't available to this build. Sign the app with a development team."
        case .unexpected(let status):
            "Keychain error \(status)."
        }
    }

    init(status: OSStatus) {
        switch status {
        case errSecItemNotFound: self = .notFound
        case errSecUserCanceled: self = .cancelled
        case errSecAuthFailed: self = .authenticationFailed
        case errSecMissingEntitlement, errSecNotAvailable, errSecInteractionNotAllowed:
            self = .unavailable(status)
        default: self = .unexpected(status)
        }
    }
}

/// Keychain-backed ``VaultKeyStore`` using the data protection keychain on
/// both platforms.
struct KeychainVaultKeyStore: VaultKeyStore {
    var service = "com.kafkade.brega.vault-key"

    private func syncedAccount(_ vaultId: String) -> String { "synced:\(vaultId)" }

    func save(_ key: Data, vaultId: String) -> Bool {
        do {
            try saveSynced(key, vaultId: vaultId)
            return true
        } catch {
            return false
        }
    }

    func hasSyncedKey(vaultId: String) -> Bool {
        var query = base(account: syncedAccount(vaultId))
        query[kSecAttrSynchronizable as String] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func loadSyncedKey(vaultId: String) throws -> Data {
        var query = base(account: syncedAccount(vaultId))
        query[kSecAttrSynchronizable as String] = true
        return try read(query)
    }

    func delete(vaultId: String) {
        remove(account: syncedAccount(vaultId), synchronizable: true)
    }

    func deleteEarlierBuildDeviceCopies() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix("device:")
            else { continue }
            remove(account: account, synchronizable: false)
        }
    }

    func listSyncedVaultIds() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return [] }
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix("synced:")
            else { return nil }
            return String(account.dropFirst("synced:".count))
        }
    }

    // MARK: - Internals

    private func saveSynced(_ key: Data, vaultId: String) throws {
        remove(account: syncedAccount(vaultId), synchronizable: true)
        var query = base(account: syncedAccount(vaultId))
        query[kSecValueData as String] = key
        query[kSecAttrSynchronizable as String] = true
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultKeyError(status: status) }
    }

    private func base(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func read(_ query: [String: Any]) throws -> Data {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw VaultKeyError(status: status) }
        guard let data = result as? Data, data.count == 32 else {
            throw VaultKeyError.unexpected(errSecDecode)
        }
        return data
    }

    private func remove(account: String, synchronizable: Bool) {
        var query = base(account: account)
        query[kSecAttrSynchronizable as String] = synchronizable
        SecItemDelete(query as CFDictionary)
    }
}

/// In-memory ``VaultKeyStore`` for tests and UI-test launches.
final class InMemoryVaultKeyStore: VaultKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var synced: [String: Data] = [:]
    private var earlierBuildDeviceCopies: Set<String> = []
    /// Whether `save` stores the synced copy.
    var syncAvailable = true

    init() {}

    func save(_ key: Data, vaultId: String) -> Bool {
        lock.withLock {
            if syncAvailable { synced[vaultId] = key }
            return syncAvailable
        }
    }

    func hasSyncedKey(vaultId: String) -> Bool { lock.withLock { synced[vaultId] != nil } }

    func loadSyncedKey(vaultId: String) throws -> Data {
        try lock.withLock {
            guard let key = synced[vaultId] else { throw VaultKeyError.notFound }
            return key
        }
    }

    func delete(vaultId: String) {
        lock.withLock { synced[vaultId] = nil }
    }

    /// All vault ids with a synced copy (tests).
    var syncedVaultIds: Set<String> { lock.withLock { Set(synced.keys) } }

    func listSyncedVaultIds() -> [String] { lock.withLock { synced.keys.sorted() } }

    /// Put a synced copy here, as iCloud Keychain would from another device.
    func setSyncedKey(_ key: Data, vaultId: String) { lock.withLock { synced[vaultId] = key } }

    /// A device-only copy an earlier build kept (tests).
    func setEarlierBuildDeviceCopy(vaultId: String) {
        lock.withLock { _ = earlierBuildDeviceCopies.insert(vaultId) }
    }

    var hasEarlierBuildDeviceCopies: Bool { lock.withLock { !earlierBuildDeviceCopies.isEmpty } }

    func deleteEarlierBuildDeviceCopies() {
        lock.withLock { earlierBuildDeviceCopies.removeAll() }
    }
}

/// Asks the user to prove presence (biometrics or device password).
protocol UserPresenceCheck: Sendable {
    func authenticate(reason: String) async throws
}

/// ``UserPresenceCheck`` via LocalAuthentication.
struct SystemUserPresenceCheck: UserPresenceCheck {
    func authenticate(reason: String) async throws {
        let context = LAContext()
        do {
            _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch let error as LAError where error.code == .userCancel || error.code == .appCancel
            || error.code == .systemCancel
        {
            throw VaultKeyError.cancelled
        } catch {
            throw VaultKeyError.authenticationFailed
        }
    }
}

/// ``UserPresenceCheck`` that always succeeds or always fails (tests).
struct FixedUserPresenceCheck: UserPresenceCheck {
    var result: VaultKeyError?
    func authenticate(reason: String) async throws {
        if let result { throw result }
    }
}
