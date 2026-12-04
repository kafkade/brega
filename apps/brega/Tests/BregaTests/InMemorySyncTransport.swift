import Foundation
@testable import Brega

/// In-memory ``SyncTransport`` that several app clients share in tests: an
/// append-only feed in first-push order (like a CloudKit zone). Can go
/// offline, and can hold pulls until released.
actor InMemorySyncTransport: SyncTransport {

    struct Offline: Error {}

    /// Everything stored, in feed order.
    private(set) var blobs: [SyncBlob] = []
    /// Push attempts that reached the transport.
    private(set) var pushAttempts = 0
    private var offline = false
    private var failPushes = false
    /// Pulls fail after this many more succeed (`nil`: never).
    private var pullsBeforeFailure: Int?
    private let pageSize: Int
    private var holdingPulls = false
    private var heldPulls: [CheckedContinuation<Void, Never>] = []

    init(pageSize: Int = 2) {
        self.pageSize = pageSize
    }

    func setOffline(_ value: Bool) { offline = value }

    /// Pulls work but pushes fail.
    func setFailPushes(_ value: Bool) { failPushes = value }

    /// Let `count` more pulls succeed, then fail the rest.
    func failPulls(after count: Int?) { pullsBeforeFailure = count }

    /// Suspend pulls until ``releasePulls()``.
    func holdPulls() { holdingPulls = true }

    func releasePulls() {
        holdingPulls = false
        heldPulls.forEach { $0.resume() }
        heldPulls = []
    }

    var heldPullCount: Int { heldPulls.count }

    func push(_ blob: SyncBlob) async throws {
        pushAttempts += 1
        if offline || failPushes { throw Offline() }
        if !blobs.contains(where: { $0.id == blob.id }) {
            blobs.append(blob)
        }
    }

    func pull(after cursor: Data?) async throws -> SyncPage {
        if holdingPulls {
            await withCheckedContinuation { heldPulls.append($0) }
        }
        if offline { throw Offline() }
        if let left = pullsBeforeFailure {
            if left == 0 { throw Offline() }
            pullsBeforeFailure = left - 1
        }
        let from = cursor.map { Int($0.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }) } ?? 0
        let to = min(from + pageSize, blobs.count)
        var next = UInt64(to).bigEndian
        return SyncPage(
            blobs: blobs[from..<to].map(\.data),
            cursor: Data(bytes: &next, count: 8),
            hasMore: to < blobs.count
        )
    }
}
