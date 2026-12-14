import Foundation

/// A field of a ``SyncRecord``. Bytes go in the record; an asset is stored
/// beside it (a `CKAsset` in CloudKit) for values too large for a record.
enum SyncValue: Sendable, Equatable {
    case int(Int64)
    case bytes(Data)
    case asset(Data)
}

/// One record in the vault's iCloud zone (ADR-024). `changeTag` is set by
/// the database on every save and is `nil` on a record not yet saved.
struct SyncRecord: Sendable, Equatable {
    let name: String
    var fields: [String: SyncValue]
    var changeTag: String?

    init(name: String, fields: [String: SyncValue] = [:], changeTag: String? = nil) {
        self.name = name
        self.fields = fields
        self.changeTag = changeTag
    }

    func int(_ key: String) -> Int64? {
        if case .int(let v)? = fields[key] { return v }
        return nil
    }

    func bytes(_ key: String) -> Data? {
        switch fields[key] {
        case .bytes(let d)?, .asset(let d)?: d
        default: nil
        }
    }
}

/// When a write in a ``SyncDatabase/save(_:)`` may apply.
enum SyncWriteCondition: Sendable, Equatable {
    /// The record must not exist yet.
    case absent
    /// The stored record must still have this change tag.
    case unchanged(String)
    /// Overwrite whatever is stored.
    case any
}

struct SyncWrite: Sendable, Equatable {
    let record: SyncRecord
    let condition: SyncWriteCondition
}

/// Why a ``SyncDatabase`` call failed, in the terms sync status uses.
enum SyncDatabaseError: Error, Equatable, Sendable {
    /// A write's condition failed; nothing in the save was applied. Names
    /// the records whose condition failed.
    case conflict(Set<String>)
    /// The zone doesn't exist (never created, or deleted).
    case zoneMissing
    case notSignedIn
    case quotaExceeded
    /// No network, or the service is unreachable or rate-limiting.
    case network
    case other(String)
}

/// The private iCloud zone brega syncs through (ADR-024), behind a protocol
/// so the transport's logic runs in tests without iCloud. `CKDatabase` backs
/// it in signed builds.
protocol SyncDatabase: Sendable {
    /// The named records that exist. Throws ``SyncDatabaseError/zoneMissing``
    /// if the zone doesn't.
    func fetch(_ names: [String]) async throws -> [String: SyncRecord]
    /// Apply every write or none. All writes in one call use either
    /// conditional (`absent`, `unchanged`) or `any` conditions, not both.
    func save(_ writes: [SyncWrite]) async throws
    /// Create the zone if it doesn't exist.
    func createZone() async throws
    /// Ask for a silent notification when the zone changes (D2).
    func ensureSubscription() async throws
    /// An identifier of the signed-in iCloud account, to notice a switch
    /// (research R11).
    func accountID() async throws -> String
}
