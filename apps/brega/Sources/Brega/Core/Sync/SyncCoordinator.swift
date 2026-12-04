import Foundation
import BregaSwift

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
    /// Why the last round failed; `nil` after a successful one.
    private(set) var lastError: String?
    /// Rounds started (for tests and diagnostics).
    private(set) var rounds = 0

    /// Runs after a round applied remote changes, before it pushes, so writes
    /// it makes (e.g. focus crediting work) go out in the same round.
    @ObservationIgnored var onRemoteChanges: (@MainActor () async -> Void)?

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
            var cursor = try await ws.syncCursor()
            guard gen == generation else { return }
            while true {
                let page = try await transport.pull(after: cursor)
                guard gen == generation else { return }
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
            lastSyncedAt = Date()
            lastError = nil
        } catch {
            guard gen == generation else { return }
            lastError = Self.describe(error)
            if applied > 0 { await onRemoteChanges?() }
        }
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? BregaError, case .StorageError(let message) = e {
            return message
        }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
