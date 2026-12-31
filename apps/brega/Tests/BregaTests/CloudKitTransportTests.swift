import Foundation
import XCTest

@testable import Brega
import BregaSwift

// The in-memory iCloud zone exists in debug builds only; Release test runs
// (the on-device timings, N-07) leave these tests out.
#if DEBUG

/// The iCloud feed layout (ADR-024) over ``FakeSyncDatabase``: order,
/// idempotent pushes, conflicts, gaps, resets, large blobs, versions, and
/// outages (spec 001 FR-008, FR-009, FR-011, FR-015, SC-006).
final class CloudKitTransportTests: XCTestCase {

    private func blob(_ id: String, _ bytes: Int = 8) -> SyncBlob {
        SyncBlob(id: id, data: Data(repeating: UInt8(id.utf8.first ?? 0), count: bytes))
    }

    /// A zone holding an empty feed.
    private func claimedDatabase(epoch: Data = Data(repeating: 1, count: 16)) async -> FakeSyncDatabase {
        let db = FakeSyncDatabase()
        await db.put(ICloudFeed.Head(seq: 0, epoch: epoch, vaultTag: Data(repeating: 9, count: 16)).record)
        return db
    }

    private func pullAll(_ t: CloudKitSyncTransport, after cursor: Data? = nil) async throws -> (ids: [Data], cursor: Data?) {
        var cursor = cursor
        var all: [Data] = []
        while true {
            let page = try await t.pull(after: cursor)
            XCTAssertFalse(page.feedReset)
            all += page.blobs
            cursor = page.cursor
            if !page.hasMore { return (all, cursor) }
        }
    }

    func testPushesFromTwoWritersKeepFirstPushOrder() async throws {
        let db = await claimedDatabase()
        let a = CloudKitSyncTransport(database: db, pageSize: 2)
        let b = CloudKitSyncTransport(database: db, pageSize: 2)
        try await a.push(blob("a1"))
        try await b.push(blob("b1"))
        try await a.push(blob("a2"))
        let pulled = try await pullAll(b)
        XCTAssertEqual(pulled.ids, [blob("a1").data, blob("b1").data, blob("a2").data])
        let headRecord = await db.record(ICloudFeed.headName)
        XCTAssertEqual(headRecord.flatMap(ICloudFeed.Head.init)?.seq, 3)
    }

    func testPushingAKnownBlobChangesNothing() async throws {
        let db = await claimedDatabase()
        let t = CloudKitSyncTransport(database: db)
        try await t.push(blob("x"))
        try await t.push(blob("x"))
        let pulled = try await pullAll(t)
        XCTAssertEqual(pulled.ids.count, 1)
    }

    func testAPushRacingAnotherDeviceRetriesAfterIt() async throws {
        let db = await claimedDatabase()
        let t = CloudKitSyncTransport(database: db, backoff: { _ in })
        // Another device appends between our read of head and our save.
        let epoch = Data(repeating: 1, count: 16)
        await db.injectBeforeNextSave([
            SyncRecord(name: ICloudFeed.blobName(1), fields: ["data": .bytes(Data("other".utf8))]),
            SyncRecord(name: ICloudFeed.indexName("other")),
            ICloudFeed.Head(seq: 1, epoch: epoch, vaultTag: Data(repeating: 9, count: 16)).record,
        ])
        try await t.push(blob("mine"))
        let pulled = try await pullAll(t)
        XCTAssertEqual(pulled.ids, [Data("other".utf8), blob("mine").data])
    }

    func testAMissingBlobFailsThePullInsteadOfSkippingIt() async throws {
        let db = await claimedDatabase()
        let t = CloudKitSyncTransport(database: db, pageSize: 10)
        for id in ["a", "b", "c"] { try await t.push(blob(id)) }
        await db.remove(ICloudFeed.blobName(2))
        do {
            _ = try await t.pull(after: nil)
            XCTFail("a gap must fail the pull")
        } catch SyncTransportError.gap(let seq) {
            XCTAssertEqual(seq, 2)
        }
    }

    func testAMissingZoneIsReportedAndANewEpochResetsTheFeed() async throws {
        let db = await claimedDatabase()
        let t = CloudKitSyncTransport(database: db)
        try await t.push(blob("a"))
        let cursor = try await pullAll(t).cursor

        await db.deleteZone()
        do {
            _ = try await t.pull(after: cursor)
            XCTFail("expected feedMissing")
        } catch SyncTransportError.feedMissing {}
        do {
            try await t.push(blob("b"))
            XCTFail("expected feedMissing")
        } catch SyncTransportError.feedMissing {}

        // Another device recreated the feed.
        await db.put(ICloudFeed.Head(seq: 0, epoch: Data(repeating: 2, count: 16), vaultTag: Data(repeating: 9, count: 16)).record)
        let page = try await t.pull(after: cursor)
        XCTAssertTrue(page.feedReset)
        XCTAssertTrue(page.blobs.isEmpty)
    }

    func testLargeBlobsAreStoredAsAssets() async throws {
        let db = await claimedDatabase()
        let t = CloudKitSyncTransport(database: db)
        let large = blob("L", ICloudFeed.inlineLimit + 1)
        try await t.push(large)
        try await t.push(blob("s"))
        let first = await db.record(ICloudFeed.blobName(1))
        let second = await db.record(ICloudFeed.blobName(2))
        guard case .asset? = first?.fields["data"] else {
            return XCTFail("a large blob must be an asset")
        }
        guard case .bytes? = second?.fields["data"] else {
            return XCTFail("a small blob stays inline")
        }
        let pulled = try await pullAll(t)
        XCTAssertEqual(pulled.ids, [large.data, blob("s").data])
    }

    func testAFeedFromANewerBuildIsReportedAsSuch() async throws {
        let db = FakeSyncDatabase()
        await db.put(ICloudFeed.Head(seq: 0, epoch: Data(count: 16), vaultTag: Data(count: 16), format: 2).record)
        let t = CloudKitSyncTransport(database: db)
        do {
            _ = try await t.pull(after: nil)
            XCTFail("expected needsNewerVersion")
        } catch SyncTransportError.needsNewerVersion {}
        do {
            try await t.push(blob("a"))
            XCTFail("expected needsNewerVersion")
        } catch SyncTransportError.needsNewerVersion {}
        XCTAssertEqual(SyncCoordinator.reason(for: SyncTransportError.needsNewerVersion), .needsNewerVersion)
    }

    func testCursorRoundTripsAndUnknownCursorsStartOver() {
        let c = ICloudFeed.Cursor(epoch: Data(repeating: 7, count: 16), seq: 1_234_567)
        XCTAssertEqual(ICloudFeed.Cursor(c.data), c)
        XCTAssertEqual(c.data.count, 25)
        XCTAssertNil(ICloudFeed.Cursor(Data([0, 0, 0, 0, 0, 0, 0, 1])))
        XCTAssertNil(ICloudFeed.Cursor(nil))
    }

    // MARK: - App clients over the fake zone

    @MainActor
    func testOutagesQueueEditsAndSendThemInOrderLater() async throws {
        let h = try ICloudHarness()
        defer { h.cleanUp() }
        let keysA = InMemoryVaultKeyStore()
        let a = h.makeState("a", keyStore: keysA)
        _ = try await h.firstDevice(a)
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await b.checkICloud()
        await b.joinICloudVault()
        XCTAssertEqual(b.phase, .unlocked)

        for (failure, reason) in [
            (SyncDatabaseError.quotaExceeded, SyncPauseReason.storageFull),
            (.network, .offline),
            (.notSignedIn, .notSignedIn),
        ] {
            await h.database.setFailure(failure)
            _ = try await a.client.addTask(TaskDraft(title: "During \(reason)"))
            await a.sync?.syncNow()
            XCTAssertEqual(a.sync?.status, .paused(reason))
            // Local use continues.
            let onA = try await h.titles(a)
            XCTAssertTrue(onA.contains("During \(reason)"))
        }
        await h.database.setFailure(nil)
        await h.settle([a, b])
        let onA = try await h.titles(a)
        let onB = try await h.titles(b)
        XCTAssertEqual(onB, onA)
        XCTAssertEqual(onB.count, 3)
        if case .idle(let at)? = a.sync?.status { XCTAssertNotNil(at) } else { XCTFail("idle after recovery") }
    }

    @MainActor
    func testNothingStoredInTheZoneRevealsPlaintext() async throws {
        let h = try ICloudHarness()
        defer { h.cleanUp() }
        let keysA = InMemoryVaultKeyStore()
        let a = h.makeState("a", keyStore: keysA)
        _ = try await h.firstDevice(a)
        let marker = "PLAINTEXT-MARKER-274"
        _ = try await a.client.addTask(TaskDraft(title: marker, notes: marker))
        await a.sync?.syncNow()

        let records = await h.database.allRecords
        XCTAssertTrue(records.contains { $0.name == ICloudFeed.headerRName }, "header-r was uploaded")
        XCTAssertTrue(records.contains { $0.name == ICloudFeed.headerKName })
        let vaultId = try XCTUnwrap(keysA.syncedVaultIds.first)
        for record in records {
            XCTAssertFalse(record.name.contains(marker))
            XCTAssertFalse(record.name.contains(vaultId))
            for value in record.fields.values {
                guard case .bytes(let d) = value else { continue }
                XCTAssertNil(d.range(of: Data(marker.utf8)), "\(record.name) reveals the marker")
                XCTAssertNil(d.range(of: Data(vaultId.utf8)), "\(record.name) reveals the vault id")
                XCTAssertNil(d.range(of: Data("BRGA".utf8)), "\(record.name) holds a plain header")
            }
        }
    }

    @MainActor
    func testADeletedZoneIsClaimedAgainAndEveryDeviceReuploads() async throws {
        let h = try ICloudHarness()
        defer { h.cleanUp() }
        let keysA = InMemoryVaultKeyStore()
        let a = h.makeState("a", keyStore: keysA)
        _ = try await h.firstDevice(a)
        _ = try await a.client.addTask(TaskDraft(title: "Before"))
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await h.settle([a])
        await b.checkICloud()
        await b.joinICloudVault()
        _ = try await b.client.addTask(TaskDraft(title: "From B"))
        await h.settle([a, b])

        await h.database.deleteZone()
        _ = try await a.client.addTask(TaskDraft(title: "After"))
        await h.settle([a, b])
        for s in [a, b] {
            let titles = try await h.titles(s)
            XCTAssertEqual(titles, ["After", "Before", "From B"])
            XCTAssertNil(s.sync?.lastError)
        }
        // A fresh device needs only the new feed.
        let keysC = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysC)
        let c = h.makeState("c", keyStore: keysC)
        await c.checkICloud()
        await c.joinICloudVault()
        let onC = try await h.titles(c)
        XCTAssertEqual(onC, ["After", "Before", "From B"])
    }

    @MainActor
    func testOfflineAndSameFieldEditsConvergeThroughTheICloudFeed() async throws {
        let h = try ICloudHarness()
        defer { h.cleanUp() }
        let keysA = InMemoryVaultKeyStore()
        let a = h.makeState("a", keyStore: keysA)
        _ = try await h.firstDevice(a)
        let id = try await a.client.addTask(TaskDraft(title: "Plan trip")).id
        await a.sync?.syncNow()
        let keysB = InMemoryVaultKeyStore()
        try h.syncKeychain(from: keysA, to: keysB)
        let b = h.makeState("b", keyStore: keysB)
        await b.checkICloud()
        await b.joinICloudVault()

        await h.database.setFailure(.network)
        func edit(_ s: AppState, _ change: (inout TaskDraft) -> Void) async throws {
            let found = try await s.client.getTask(id: id)
            var draft = TaskDraft(try XCTUnwrap(found))
            change(&draft)
            _ = try await s.client.updateTask(try XCTUnwrap(found), to: draft)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await edit(a) { $0.notes = "Book flights" }
        try await edit(a) { $0.title = "Plan trip to Lisbon" }
        try await edit(b) { $0.title = "Plan trip to Tokyo" }
        _ = try await a.client.addTask(TaskDraft(title: "Only on A"))
        _ = try await b.client.addTask(TaskDraft(title: "Only on B"))
        for s in [a, b] { await s.sync?.syncNow() }

        await h.database.setFailure(nil)
        await h.settle([a, b])
        for s in [a, b] {
            let found = try await s.client.getTask(id: id)
            let task = try XCTUnwrap(found)
            XCTAssertEqual(task.title, "Plan trip to Tokyo")
            XCTAssertEqual(task.notes, "Book flights")
            let titles = try await h.titles(s)
            XCTAssertEqual(titles, ["Only on A", "Only on B", "Plan trip to Tokyo"])
        }
    }
}

#endif
