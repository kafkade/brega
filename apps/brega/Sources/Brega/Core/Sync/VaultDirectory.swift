import Foundation

/// The vault in the owner's iCloud zone, as a device sees it before joining
/// or syncing (ADR-024).
struct RemoteVault: Sendable, Equatable {
    /// Opaque tag of the vault the zone holds; compare with
    /// `BregaWorkspace.vaultTag()`.
    let vaultTag: Data
    /// Sealed under the recovery code; `nil` until a device that knows the
    /// code uploads it (research R13).
    let headerR: Data?
    /// Sealed under the Vault Key.
    let headerK: Data?
    /// Change tag of `header-k`, to notice a reset recovery code.
    let headerKTag: String?
}

/// Finding, claiming, and resealing the vault in iCloud (ADR-024): the
/// zone's `head` and sealed header records. Blobs go through
/// ``CloudKitSyncTransport``.
struct VaultDirectory: Sendable {

    enum ClaimResult: Equatable, Sendable {
        /// The zone holds this vault. `created`: this call created its
        /// feed, so the device must upload its whole history
        /// (`resetSyncFeed()`).
        case claimed(created: Bool)
        /// The zone holds a different vault (D4).
        case otherVault(RemoteVault)
    }

    let database: any SyncDatabase

    /// The vault in iCloud, or `nil` if the zone holds none yet.
    func remoteVault() async throws -> RemoteVault? {
        let records: [String: SyncRecord]
        do {
            records = try await database.fetch([ICloudFeed.headName, ICloudFeed.headerRName, ICloudFeed.headerKName])
        } catch SyncDatabaseError.zoneMissing {
            return nil
        }
        guard let headRecord = records[ICloudFeed.headName] else { return nil }
        guard let head = ICloudFeed.Head(headRecord), head.format <= ICloudFeed.format else {
            throw SyncTransportError.needsNewerVersion
        }
        return RemoteVault(
            vaultTag: head.vaultTag,
            headerR: records[ICloudFeed.headerRName]?.bytes("sealed"),
            headerK: records[ICloudFeed.headerKName]?.bytes("sealed"),
            headerKTag: records[ICloudFeed.headerKName]?.changeTag
        )
    }

    /// Make the zone hold this vault: create it with an empty feed and the
    /// sealed headers, unless a vault is already there. `headerR` is `nil`
    /// when the recovery code isn't known (research R13). After a new claim
    /// the caller resets its sync position so its whole history is uploaded.
    func claim(tag: Data, headerR: Data?, headerK: Data) async throws -> ClaimResult {
        try await database.createZone()
        var created = false
        if try await remoteVault() == nil {
            // `head` first: if another vault won the race, its headers stay.
            let head = ICloudFeed.Head(seq: 0, epoch: ICloudFeed.randomEpoch(), vaultTag: tag)
            do {
                try await database.save([SyncWrite(record: head.record, condition: .absent)])
                created = true
            } catch SyncDatabaseError.conflict {
                // Another device claimed it first; compare below.
            }
        }
        guard let existing = try await remoteVault() else { throw SyncTransportError.busy }
        guard existing.vaultTag == tag else { return .otherVault(existing) }
        // Also repairs a claim interrupted before its headers were stored.
        if existing.headerK == nil || (existing.headerR == nil && headerR != nil) {
            try await resealHeaders(
                headerR: existing.headerR == nil ? headerR : nil,
                headerK: existing.headerK == nil ? headerK : nil
            )
        }
        return .claimed(created: created)
    }

    /// Store the sealed headers, replacing what's there (after a
    /// recovery-code reset, or the first upload of `header-r`).
    func resealHeaders(headerR: Data?, headerK: Data?) async throws {
        var writes: [SyncWrite] = []
        if let headerR {
            writes.append(SyncWrite(
                record: SyncRecord(name: ICloudFeed.headerRName, fields: ["sealed": .bytes(headerR)]),
                condition: .any
            ))
        }
        if let headerK {
            writes.append(SyncWrite(
                record: SyncRecord(name: ICloudFeed.headerKName, fields: ["sealed": .bytes(headerK)]),
                condition: .any
            ))
        }
        guard !writes.isEmpty else { return }
        try await database.save(writes)
    }
}
