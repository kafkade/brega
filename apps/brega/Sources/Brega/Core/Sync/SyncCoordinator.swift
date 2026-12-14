import Foundation
import BregaSwift

/// Why sync isn't working right now (spec 001 FR-010). Local use always
/// continues.
enum SyncPauseReason: Equatable, Sendable {
    case notSignedIn
    case differentAccount
    case storageFull
    case offline
    case needsNewerVersion
    case changeTooLarge
    /// The owner chose to keep this vault on this device only (D4).
    case localOnly
    /// iCloud holds a different vault (D4).
    case otherVault
    case other(String)

    var message: String {
        switch self {
        case .notSignedIn: "Sign in to iCloud to sync."
        case .differentAccount: "Signed in to a different iCloud account. Sync is paused."
        case .storageFull: "iCloud storage is full. Changes will sync when there's space."
        case .offline: "Can't reach iCloud. Changes will sync when you're online."
        case .needsNewerVersion: "Update brega to keep syncing: your other device uses a newer version."
        case .changeTooLarge: "A change is too large to sync."
        case .localOnly: "This vault stays on this device and doesn't sync."
        case .otherVault: "iCloud holds a different vault. This one isn't syncing."
        case .other(let message): message
        }
    }
}

/// Thrown by the app's sync hooks to pause with a specific reason.
struct SyncPauseError: Error, Equatable {
    let reason: SyncPauseReason
}

/// What Settings shows about sync.
enum SyncStatus: Equatable, Sendable {
    case idle(lastSyncedAt: Date?)
    case syncing
    case paused(SyncPauseReason)
}

/// The app's sync loop (#242): when to sync and moving blobs between the
/// core and a ``SyncTransport``. The core decides what to push and apply.
///
/// A round pulls every page (the core captures local edits before applying
/// each), lets the app react to remote changes, then pushes the outbox one
/// blob at a time, marking each once stored. Triggers: unlock and coming to
/// the foreground sync now; local changes sync after a short debounce. A
/// trigger during a round runs one more round after it. ``stop()`` (on lock)
/// fences off a round in flight: its results and errors are dropped.
@MainActor
@Observable
final class SyncCoordinator {

    private(set) var isSyncing = false
    private(set) var lastSyncedAt: Date?
    /// Why sync isn't working: the last round's failure, or a pause the app
    /// set (``pause(_:)``). `nil` after a successful round.
    private(set) var pauseReason: SyncPauseReason?
    /// Why the last round failed; `nil` after a successful one.
    var lastError: String? { pauseReason?.message }

    var status: SyncStatus {
        if let pauseReason { return .paused(pauseReason) }
        return isSyncing ? .syncing : .idle(lastSyncedAt: lastSyncedAt)
    }
    /// Rounds started (for tests and diagnostics).
    private(set) var rounds = 0

    /// Runs after a round applied remote changes, before it pushes, so writes
    /// it makes (e.g. focus crediting work) go out in the same round.
    @ObservationIgnored var onRemoteChanges: (@MainActor () async -> Void)?

    /// There is no feed for this vault in iCloud (never claimed, or its zone
    /// was deleted): claim it, or throw to pause. The round then resets the
    /// core's sync position and uploads everything (FR-015).
    @ObservationIgnored var onFeedMissing: (@MainActor () async throws -> Void)?

    /// Runs before each round reaches the transport; throw to pause (e.g.
    /// iCloud holds another vault, or the account changed).
    @ObservationIgnored var beforeRound: (@MainActor (BregaWorkspace) async throws -> Void)?

    /// Runs at the end of every successful round (e.g. to adopt a recovery
    /// code reset on another device).
    @ObservationIgnored var afterRound: (@MainActor (BregaWorkspace) async -> Void)?

    @ObservationIgnored private let transport: any SyncTransport
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var workspace: BregaWorkspace?
    /// Bumped by ``start(_:)`` and ``stop()``; a round checks it after every
    /// suspension.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// Blobs per core call: bounds how long one call holds the vault.
    static let blobsPerCall: UInt32 = 4

    init(transport: any SyncTransport, debounce: Duration = .seconds(2)) {
        self.transport = transport
        self.debounce = debounce
    }

    /// Sync this unlocked workspace from now on.
    func start(_ workspace: BregaWorkspace) {
        stop()
        pauseReason = nil
        self.workspace = workspace
    }

    /// Stop syncing (the vault is locking): drop pending triggers and fence
    /// off the round in flight.
    func stop() {
        generation &+= 1
        workspace = nil
        pending?.cancel()
        pending = nil
        running = nil
        runAgain = false
        isSyncing = false
    }

    /// Stop syncing for `reason` until the next ``start(_:)`` (e.g. the
    /// owner keeps this vault local, or the iCloud account changed).
    func pause(_ reason: SyncPauseReason) {
        stop()
        pauseReason = reason
    }

    /// Sync now (unlock, foreground), without waiting.
    func syncSoon() {
        schedule(after: .zero)
    }

    /// Local data changed: sync after the debounce, so a burst of edits
    /// syncs once.
    func localDataChanged() {
        schedule(after: debounce)
    }

    /// Wait until no trigger is pending and no round is running.
    func waitUntilIdle() async {
        while let task = pending ?? running {
            await task.value
            if pending == task { pending = nil }
        }
    }

    /// Run a round now, or one more after the round in progress.
    func syncNow() async {
        await syncNow(in: generation)
    }

    /// ``syncNow()`` for the session `gen` only (a trigger scheduled before a
    /// lock does nothing after it).
    private func syncNow(in gen: Int) async {
        guard gen == generation, workspace != nil else { return }
        if let running {
            runAgain = true
            await running.value
            return
        }
        let gen = generation
        let task = Task { await self.loop(gen) }
        running = task
        await task.value
    }

    private func schedule(after delay: Duration) {
        guard workspace != nil else { return }
        pending?.cancel()
        let gen = generation
        let task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.syncNow(in: gen)
        }
        pending = task
        Task { [weak self] in
            await task.value
            if self?.pending == task { self?.pending = nil }
        }
    }

    private func loop(_ gen: Int) async {
        repeat {
            guard gen == generation else { return }
            runAgain = false
            await round(gen)
        } while runAgain && gen == generation
        if gen == generation { running = nil }
    }

    private func round(_ gen: Int) async {
        guard let ws = workspace else { return }
        rounds += 1
        isSyncing = true
        defer { if gen == generation { isSyncing = false } }
        // Pages already applied stay applied when a later step fails: reload
        // for them either way.
        var applied: UInt32 = 0
        do {
            try await beforeRound?(ws)
            guard gen == generation else { return }
            var cursor = try await ws.syncCursor()
            guard gen == generation else { return }
            var resets = 0
            while true {
                let page: SyncPage
                do {
                    page = try await transport.pull(after: cursor)
                } catch SyncTransportError.feedMissing where onFeedMissing != nil && resets < 2 {
                    try await onFeedMissing?()
                    guard gen == generation else { return }
                    try await ws.resetSyncFeed()
                    resets += 1
                    cursor = nil
                    continue
                }
                guard gen == generation else { return }
                if page.feedReset {
                    // The feed was replaced: upload everything again and pull
                    // the new feed from its start.
                    guard resets < 2 else { throw SyncTransportError.busy }
                    try await ws.resetSyncFeed()
                    resets += 1
                    cursor = nil
                    continue
                }
                let summary = try await ws.applySyncPulled(page.blobs, cursor: page.cursor, hasMore: page.hasMore)
                guard gen == generation else { return }
                applied += summary.applied
                cursor = page.cursor
                if !page.hasMore { break }
            }
            if applied > 0 {
                applied = 0
                await onRemoteChanges?()
                guard gen == generation else { return }
            }
            var collect = true
            while true {
                let out = try await ws.syncOutbound(collect: collect, maxBlobs: Self.blobsPerCall)
                collect = false
                for blob in out.blobs {
                    guard gen == generation else { return }
                    try await transport.push(SyncBlob(id: blob.id, data: blob.data))
                    // Stored: mark it even if the vault locked meanwhile
                    // (a locked workspace refuses; it's offered again).
                    try await ws.markSyncPushed(blob.mark)
                }
                if !out.more { break }
            }
            guard gen == generation else { return }
            await afterRound?(ws)
            guard gen == generation else { return }
            lastSyncedAt = Date()
            pauseReason = nil
        } catch {
            guard gen == generation else { return }
            pauseReason = Self.reason(for: error)
            if applied > 0 { await onRemoteChanges?() }
        }
    }

    /// The pause reason to show for a failed round.
    nonisolated static func reason(for error: Error) -> SyncPauseReason {
        switch error {
        case let e as SyncPauseError:
            return e.reason
        case let e as SyncDatabaseError:
            switch e {
            case .notSignedIn: return .notSignedIn
            case .quotaExceeded: return .storageFull
            case .network: return .offline
            case .zoneMissing, .conflict: return .other("iCloud changed during sync. It will try again.")
            case .other(let message): return .other(message)
            }
        case let e as SyncTransportError:
            switch e {
            case .needsNewerVersion: return .needsNewerVersion
            case .busy: return .other("iCloud is busy. Sync will try again.")
            case .feedMissing: return .other("This vault isn't in iCloud yet.")
            case .gap: return .other("A change is missing from iCloud. Sync will try again.")
            }
        case let e as BregaError:
            if case .StorageError(let message) = e {
                if message.contains("newer version") { return .needsNewerVersion }
                if message.contains("too large") { return .changeTooLarge }
                return .other(message)
            }
            return .other(String(describing: e))
        default:
            return .other((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }
}
