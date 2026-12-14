import Foundation

#if DEBUG

/// In-memory ``SyncDatabase``: one iCloud zone that several app clients
/// share in tests and UI-test launches (`-uiTestingICloud`), with change
/// tags, atomic conditional saves, and injected failures. Debug builds only.
actor InMemorySyncDatabase: SyncDatabase {

    /// `nil`: the zone doesn't exist.
    private var zone: [String: SyncRecord]?
    private var nextTag = 0
    /// Every call fails with this until cleared.
    private var failure: SyncDatabaseError?
    /// Applied (unconditionally) just before the next save, as if another
    /// device saved first.
    private var interloper: [SyncRecord]?
    private(set) var saves = 0
    var account = "account-1"

    init() {}

    // MARK: - Test controls

    func setFailure(_ error: SyncDatabaseError?) { failure = error }
    func setAccount(_ id: String) { account = id }
    func deleteZone() { zone = nil }
    func remove(_ name: String) { zone?[name] = nil }

    func put(_ record: SyncRecord) {
        if zone == nil { zone = [:] }
        zone?[record.name] = stamped(record)
    }

    func injectBeforeNextSave(_ records: [SyncRecord]) { interloper = records }

    func record(_ name: String) -> SyncRecord? { zone?[name] }

    var allRecords: [SyncRecord] { zone.map { Array($0.values) } ?? [] }

    // MARK: - SyncDatabase

    func fetch(_ names: [String]) async throws -> [String: SyncRecord] {
        if let failure { throw failure }
        guard let zone else { throw SyncDatabaseError.zoneMissing }
        var out: [String: SyncRecord] = [:]
        for name in names { out[name] = zone[name] }
        return out
    }

    func save(_ writes: [SyncWrite]) async throws {
        if let failure { throw failure }
        if let interloper {
            self.interloper = nil
            for record in interloper { put(record) }
        }
        guard var current = zone else { throw SyncDatabaseError.zoneMissing }
        let conditional = writes.filter { $0.condition != .any }
        precondition(conditional.isEmpty || conditional.count == writes.count, "mixed save conditions")
        var conflicts: Set<String> = []
        for write in writes {
            let stored = current[write.record.name]
            switch write.condition {
            case .absent where stored != nil: conflicts.insert(write.record.name)
            case .unchanged(let tag) where stored?.changeTag != tag: conflicts.insert(write.record.name)
            default: break
            }
        }
        guard conflicts.isEmpty else { throw SyncDatabaseError.conflict(conflicts) }
        for write in writes { current[write.record.name] = stamped(write.record) }
        zone = current
        saves += 1
    }

    func createZone() async throws {
        if let failure { throw failure }
        if zone == nil { zone = [:] }
    }

    func ensureSubscription() async throws {
        if let failure { throw failure }
    }

    func accountID() async throws -> String {
        if let failure { throw failure }
        return account
    }

    private func stamped(_ record: SyncRecord) -> SyncRecord {
        nextTag += 1
        var r = record
        r.changeTag = "tag-\(nextTag)"
        return r
    }
}
#endif
