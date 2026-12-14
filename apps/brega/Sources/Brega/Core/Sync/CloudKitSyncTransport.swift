import Foundation

/// Why the iCloud feed can't be used as is.
enum SyncTransportError: Error, Equatable, Sendable {
    /// The zone or its `head` record doesn't exist: this vault must claim it.
    case feedMissing
    /// A blob below `head` is missing; nothing after it is applied.
    case gap(Int64)
    /// The feed was written by a newer brega (`head.format`).
    case needsNewerVersion
    /// Other devices kept winning the race to append; try again later.
    case busy
}

/// The record layout of the vault's iCloud zone (ADR-024, spec 001
/// contracts/icloud-records.md).
enum ICloudFeed {
    static let headName = "head"
    static let headerRName = "header-r"
    static let headerKName = "header-k"
    static let format: Int64 = 1
    /// Larger blobs are stored as an asset (a record holds about 1 MB).
    static let inlineLimit = 700_000

    static func blobName(_ seq: Int64) -> String { "b-\(seq)" }

    /// Index records are named from the blob id, which is already opaque.
    static func indexName(_ blobId: String) -> String { "i-\(blobId)" }

    struct Head: Equatable, Sendable {
        var seq: Int64
        var epoch: Data
        var vaultTag: Data
        var format: Int64
        var changeTag: String?

        init(seq: Int64, epoch: Data, vaultTag: Data, format: Int64 = ICloudFeed.format, changeTag: String? = nil) {
            self.seq = seq
            self.epoch = epoch
            self.vaultTag = vaultTag
            self.format = format
            self.changeTag = changeTag
        }

        init?(_ record: SyncRecord) {
            guard let seq = record.int("seq"), let epoch = record.bytes("epoch"),
                  let tag = record.bytes("vaultTag"), let format = record.int("format")
            else { return nil }
            self.init(seq: seq, epoch: epoch, vaultTag: tag, format: format, changeTag: record.changeTag)
        }

        var record: SyncRecord {
            SyncRecord(
                name: ICloudFeed.headName,
                fields: [
                    "seq": .int(seq), "epoch": .bytes(epoch),
                    "vaultTag": .bytes(vaultTag), "format": .int(format),
                ],
                changeTag: changeTag
            )
        }
    }

    /// `0x01 ‖ epoch[16] ‖ seq (UInt64 big-endian)`.
    struct Cursor: Equatable, Sendable {
        static let version: UInt8 = 1
        let epoch: Data
        let seq: Int64

        init(epoch: Data, seq: Int64) {
            self.epoch = epoch
            self.seq = seq
        }

        /// `nil` for no cursor or one this build doesn't understand: start
        /// from the beginning of the current feed.
        init?(_ data: Data?) {
            guard let data, data.count == 25, data.first == Self.version else { return nil }
            let bytes = [UInt8](data)
            epoch = Data(bytes[1..<17])
            seq = Int64(bitPattern: bytes[17..<25].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }

        var data: Data {
            var out = Data([Self.version])
            out.append(epoch)
            let s = UInt64(bitPattern: seq)
            out.append(contentsOf: (0..<8).reversed().map { UInt8(truncatingIfNeeded: s >> (8 * $0)) })
            return out
        }
    }

    static func randomEpoch() -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }
}

/// ``SyncTransport`` over the vault's iCloud zone (ADR-024): an explicitly
/// sequenced feed. A push appends `b-<seq+1>`, its index record, and the
/// bumped `head` in one atomic save conditional on `head`'s change tag; a
/// pull reads `head` and fetches blobs by name, failing on a gap.
actor CloudKitSyncTransport: SyncTransport {

    private let database: any SyncDatabase
    private let pageSize: Int
    private let maxAttempts: Int
    private let backoff: @Sendable (Int) async -> Void

    init(
        database: any SyncDatabase,
        pageSize: Int = 50,
        maxAttempts: Int = 8,
        backoff: @escaping @Sendable (Int) async -> Void = { attempt in
            try? await Task.sleep(for: .milliseconds(50 << min(attempt, 6)))
        }
    ) {
        self.database = database
        self.pageSize = pageSize
        self.maxAttempts = maxAttempts
        self.backoff = backoff
    }

    func push(_ blob: SyncBlob) async throws {
        let index = ICloudFeed.indexName(blob.id)
        for attempt in 0..<maxAttempts {
            let head = try await readHead()
            var next = head
            next.seq += 1
            let value: SyncValue = blob.data.count <= ICloudFeed.inlineLimit
                ? .bytes(blob.data) : .asset(blob.data)
            let writes = [
                SyncWrite(
                    record: SyncRecord(name: ICloudFeed.blobName(next.seq), fields: ["data": value]),
                    condition: .absent
                ),
                SyncWrite(record: SyncRecord(name: index), condition: .absent),
                SyncWrite(record: next.record, condition: .unchanged(head.changeTag ?? "")),
            ]
            do {
                try await database.save(writes)
                return
            } catch SyncDatabaseError.conflict(let names) {
                // Already in the feed (an earlier push whose reply was lost).
                if names.contains(index), try await database.fetch([index])[index] != nil {
                    return
                }
                await backoff(attempt)
            }
        }
        throw SyncTransportError.busy
    }

    func pull(after cursor: Data?) async throws -> SyncPage {
        let head = try await readHead()
        let position = ICloudFeed.Cursor(cursor)
        if let position, position.epoch != head.epoch {
            return SyncPage(
                blobs: [], cursor: ICloudFeed.Cursor(epoch: head.epoch, seq: 0).data,
                hasMore: true, feedReset: true
            )
        }
        let from = min(position?.seq ?? 0, head.seq)
        let to = min(from + Int64(pageSize), head.seq)
        guard to > from else {
            return SyncPage(blobs: [], cursor: ICloudFeed.Cursor(epoch: head.epoch, seq: from).data, hasMore: false)
        }
        let names = (from + 1...to).map(ICloudFeed.blobName)
        let found = try await database.fetch(names)
        var blobs: [Data] = []
        for (offset, name) in names.enumerated() {
            guard let data = found[name]?.bytes("data") else {
                throw SyncTransportError.gap(from + 1 + Int64(offset))
            }
            blobs.append(data)
        }
        return SyncPage(
            blobs: blobs, cursor: ICloudFeed.Cursor(epoch: head.epoch, seq: to).data,
            hasMore: to < head.seq
        )
    }

    private func readHead() async throws -> ICloudFeed.Head {
        let records: [String: SyncRecord]
        do {
            records = try await database.fetch([ICloudFeed.headName])
        } catch SyncDatabaseError.zoneMissing {
            throw SyncTransportError.feedMissing
        }
        guard let record = records[ICloudFeed.headName] else { throw SyncTransportError.feedMissing }
        guard let head = ICloudFeed.Head(record) else {
            // Fields this build can't read: assume a newer layout.
            throw SyncTransportError.needsNewerVersion
        }
        guard head.format <= ICloudFeed.format else { throw SyncTransportError.needsNewerVersion }
        return head
    }
}
