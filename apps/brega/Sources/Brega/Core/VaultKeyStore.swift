import Foundation
import LocalAuthentication
import Security

/// Where the app keeps the vault key (ADR-022, Model A).
///
/// Two copies of the same 32-byte key:
/// - a **device-only** copy that requires Face ID / Touch ID (or the device
///   password where there is no biometric sensor) to read — everyday unlock;
/// - an **iCloud-synced** copy, readable without a prompt by this app on the
///   user's other devices — sets up a second device. The app asks for user
///   presence before using it.
protocol VaultKeyStore: Sendable {
    /// Store both copies of `vaultId`'s key, replacing existing ones. Returns
    /// whether the synced copy was stored (needs iCloud Keychain and a
    /// signed build).
    @discardableResult
    func save(_ key: Data, vaultId: String) throws -> Bool
    /// Store only the device-only copy (after the synced copy opened the vault).
    func saveDeviceCopy(_ key: Data, vaultId: String) throws
    /// Whether a device-only copy exists. Never prompts.
    func hasDeviceKey(vaultId: String) -> Bool
    /// Whether a synced copy exists. Never prompts.
    func hasSyncedKey(vaultId: String) -> Bool
    /// Read the device-only copy; shows the biometric / password prompt.
    func loadDeviceKey(vaultId: String, reason: String) throws -> Data
    /// Read the synced copy (no prompt; ask for user presence first).
    func loadSyncedKey(vaultId: String) throws -> Data
    /// Remove both copies of `vaultId`'s key.
    func delete(vaultId: String)
    /// Vault ids with a synced copy (from iCloud Keychain). Never prompts.
    func listSyncedVaultIds() -> [String]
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

    private func deviceAccount(_ vaultId: String) -> String { "device:\(vaultId)" }
    private func syncedAccount(_ vaultId: String) -> String { "synced:\(vaultId)" }

    func save(_ key: Data, vaultId: String) throws -> Bool {
        try saveDeviceCopy(key, vaultId: vaultId)
        do {
            try saveSynced(key, vaultId: vaultId)
            return true
        } catch {
            return false
        }
    }

    func saveDeviceCopy(_ key: Data, vaultId: String) throws {
        let access = try deviceAccessControl()
        remove(account: deviceAccount(vaultId), synchronizable: false)
        var query = base(account: deviceAccount(vaultId))
        query[kSecValueData as String] = key
        query[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultKeyError(status: status) }
    }

    func hasDeviceKey(vaultId: String) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = base(account: deviceAccount(vaultId))
        query[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        // An item that needs authentication reports "interaction not allowed".
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    func hasSyncedKey(vaultId: String) -> Bool {
        var query = base(account: syncedAccount(vaultId))
        query[kSecAttrSynchronizable as String] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func loadDeviceKey(vaultId: String, reason: String) throws -> Data {
        let context = LAContext()
        context.localizedReason = reason
        var query = base(account: deviceAccount(vaultId))
        query[kSecUseAuthenticationContext as String] = context
        return try read(query)
    }

    func loadSyncedKey(vaultId: String) throws -> Data {
        var query = base(account: syncedAccount(vaultId))
        query[kSecAttrSynchronizable as String] = true
        return try read(query)
    }

    func delete(vaultId: String) {
        remove(account: deviceAccount(vaultId), synchronizable: false)
        remove(account: syncedAccount(vaultId), synchronizable: true)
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

    /// Face ID / Touch ID when the device has it; the device password only
    /// on hardware without a biometric sensor. Never downgrades a device
    /// whose sensor just isn't set up.
    private func deviceAccessControl() throws -> SecAccessControl {
        let flags: SecAccessControlCreateFlags
        if BiometricService.isAvailable() {
            flags = .biometryCurrentSet
        } else if BiometricService.hardwareType() == .none {
            flags = .userPresence
        } else {
            throw VaultKeyError.biometricsNotSetUp
        }
        var cfError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags, &cfError
        ) else {
            throw VaultKeyError.unavailable(errSecParam)
        }
        return access
    }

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
    private var device: [String: Data] = [:]
    private var synced: [String: Data] = [:]
    /// What `loadDeviceKey` does instead of prompting.
    var promptResult: VaultKeyError?
    /// Whether `save` stores the synced copy.
    var syncAvailable = true

    init() {}

    func save(_ key: Data, vaultId: String) throws -> Bool {
        try saveDeviceCopy(key, vaultId: vaultId)
        lock.withLock { if syncAvailable { synced[vaultId] = key } }
        return syncAvailable
    }

    func saveDeviceCopy(_ key: Data, vaultId: String) throws {
        lock.withLock { device[vaultId] = key }
    }

    func hasDeviceKey(vaultId: String) -> Bool { lock.withLock { device[vaultId] != nil } }
    func hasSyncedKey(vaultId: String) -> Bool { lock.withLock { synced[vaultId] != nil } }

    func loadDeviceKey(vaultId: String, reason: String) throws -> Data {
        try lock.withLock {
            if let promptResult { throw promptResult }
            guard let key = device[vaultId] else { throw VaultKeyError.notFound }
            return key
        }
    }

    func loadSyncedKey(vaultId: String) throws -> Data {
        try lock.withLock {
            guard let key = synced[vaultId] else { throw VaultKeyError.notFound }
            return key
        }
    }

    func delete(vaultId: String) {
        lock.withLock { device[vaultId] = nil; synced[vaultId] = nil }
    }

    /// Simulate the OS invalidating the device copy (e.g. new fingerprint).
    func dropDeviceCopy(vaultId: String) { lock.withLock { device[vaultId] = nil } }

    /// Replace the device copy with arbitrary bytes (tests).
    func setDeviceKey(_ key: Data, vaultId: String) { lock.withLock { device[vaultId] = key } }

    /// All vault ids with a synced copy (tests).
    var syncedVaultIds: Set<String> { lock.withLock { Set(synced.keys) } }

    func listSyncedVaultIds() -> [String] { lock.withLock { synced.keys.sorted() } }

    /// Put a synced copy here, as iCloud Keychain would from another device.
    func setSyncedKey(_ key: Data, vaultId: String) { lock.withLock { synced[vaultId] = key } }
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
