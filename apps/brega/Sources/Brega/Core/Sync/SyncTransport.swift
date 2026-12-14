import Foundation

/// An opaque, encrypted blob of sync events. The transport stores `id` and
/// `data` and never looks inside: the core seals everything, metadata
/// included (N-01).
struct SyncBlob: Sendable, Equatable {
    let id: String
    let data: Data
}

/// Blobs after a cursor, in feed order.
struct SyncPage: Sendable {
    let blobs: [Data]
    /// Where the next pull starts.
    let cursor: Data
    /// More blobs follow this page.
    let hasMore: Bool
    /// The feed was replaced since `cursor` (ADR-024): the page is empty.
    /// Reset the core's sync position and pull again from the start.
    var feedReset: Bool = false
}

/// Moves opaque blobs between the devices of one vault (CloudKit in #274; an
/// in-memory fake in tests). The core decides what to push and what to apply
/// (ADR-023).
///
/// Contract:
/// - The feed is append-only, in the order blobs were first pushed. Pushing
///   an id the feed already has changes nothing.
/// - ``push(_:)`` returns once the blob is durably stored.
/// - ``pull(after:)`` returns the blobs after `cursor` (`nil`: from the
///   start) in feed order, never skipping one. If the feed was replaced
///   since `cursor`, it returns an empty page with `feedReset` set; if there
///   is no feed at all, it throws ``SyncTransportError/feedMissing``.
protocol SyncTransport: Sendable {
    func push(_ blob: SyncBlob) async throws
    func pull(after cursor: Data?) async throws -> SyncPage
}
