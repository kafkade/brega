// BregaSwift — idiomatic async/await wrappers around UniFFI bindings
//
// The UniFFI-generated API (in BregaFFI) is synchronous and blocking. This
// module wraps it into Swift-native patterns:
//
// * All vault and mutation calls dispatch to a background queue and
//   return via `async throws`.
// * The generated `Brega*` record/enum types are re-exported so consumers
//   only need `import BregaSwift`.
//
// ## Usage
//
// ```swift
// import BregaSwift
//
// let workspace = try await BregaWorkspace.create(
//     path: vaultURL.path,
//     password: Data("secret".utf8)
// )
// let task = try await workspace.addTask(
//     BregaNewTask(title: "Buy groceries", tags: ["errands"])
// )
// ```
//
// ## Architecture
//
// `BregaWorkspace` wraps the UniFFI `Workspace` object and dispatches
// every call onto a serial `DispatchQueue` via
// `withCheckedThrowingContinuation`. This keeps the main thread free
// for UI work while the Rust/SQLite layer processes the request.
//
// A future version (per ADR-005) will use UniFFI's native async
// support backed by a Tokio current-thread runtime, eliminating the
// Swift-side queue.

import Foundation

// Re-export the generated types (BregaTask, BregaNewTask, BregaError, …) so
// consumers only need `import BregaSwift`.
@_exported import BregaFFI

/// Serialised, `async`-friendly wrapper around the UniFFI `Workspace`.
///
/// All methods are `async throws` — they dispatch the synchronous FFI
/// call onto a background queue and return the result. Errors surface as
/// the generated ``BregaError``.
///
/// Create via ``create(path:password:)`` (new vault) or
/// ``open(path:password:)`` (existing vault).
public final class BregaWorkspace: @unchecked Sendable {
    // The queue serialises calls to the underlying SQLite connection.
    private let queue = DispatchQueue(
        label: "com.brega.workspace",
        qos: .userInitiated
    )

    private let handle: Workspace
    private let vaultPath: String

    fileprivate init(handle: Workspace, path: String) {
        self.handle = handle
        self.vaultPath = path
    }

    /// The filesystem path of the vault.
    public var path: String { vaultPath }

    /// Build signup artifacts (register body, Emergency Kit, Setup Code) for
    /// this freshly created vault. Call once after ``create(path:password:)``.
    public func signupBundle(
        secretKey: String,
        username: String,
        password: String,
        serverURL: String
    ) async throws -> BregaSignupBundle {
        try await perform { ws in
            try accountSignupBundle(
                workspace: ws,
                secretKey: secretKey,
                username: username,
                password: password,
                serverUrl: serverURL
            )
        }
    }

    // MARK: - Internal dispatch

    /// Run a synchronous FFI call on the serial queue and bridge it to
    /// `async throws`.
    private func perform<T>(
        _ body: @escaping (Workspace) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try body(self.handle))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Run a synchronous constructor off the caller's thread.
    private static func performStatic<T>(
        _ body: @escaping () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Lifecycle

    /// Create a new vault at `path` protected by `password`.
    ///
    /// - Parameters:
    ///   - path: Filesystem path for the new vault file.
    ///   - password: Raw password bytes (zeroed after use by the Rust layer).
    /// - Returns: An open `BregaWorkspace` handle plus the one-time
    ///   Emergency-Kit string encoding the generated account Secret Key.
    ///   Surface `secretKey` to the user exactly once; it is never stored.
    public static func create(
        path: String,
        password: Data
    ) async throws -> (workspace: BregaWorkspace, secretKey: String) {
        let result = try await performStatic {
            try initWorkspace(path: path, password: password)
        }
        return (BregaWorkspace(handle: result.workspace, path: path), result.secretKey)
    }

    /// Open an existing vault at `path`.
    ///
    /// - Parameters:
    ///   - path: Filesystem path to the vault file.
    ///   - password: Raw password bytes.
    ///   - secretKey: The account Secret Key (`A4-…` Emergency-Kit string).
    /// - Returns: An open `BregaWorkspace` handle.
    public static func open(
        path: String,
        password: Data,
        secretKey: String
    ) async throws -> BregaWorkspace {
        let handle = try await performStatic {
            try openWorkspace(path: path, password: password, secretKey: secretKey)
        }
        return BregaWorkspace(handle: handle, path: path)
    }

    // MARK: - This device's library (spec 003)

    /// A new random 16-byte library id.
    public static func newLibraryId() async throws -> Data {
        try await performStatic { try BregaFFI.newLibraryId() }
    }

    /// A new random 32-byte library key. Save it in the Keychain before
    /// creating the library; Rust keeps no copy.
    public static func newLibraryKey() async throws -> Data {
        try await performStatic { try BregaFFI.newLibraryKey() }
    }

    /// What `folder` holds, read without a key. An earlier build's vault at
    /// `oldPackage` comes first.
    public static func libraryStatus(folder: String, oldPackage: String? = nil) async throws -> BregaLibraryStatus {
        try await performStatic { try BregaFFI.libraryStatus(folder: folder, oldPackage: oldPackage) }
    }

    /// Create a library in `folder` with `key`, which is already in the
    /// Keychain. Refuses (``BregaError/Refused(reason:)``) if a library is
    /// already there.
    ///
    /// The recovery code comes from a one-time call on the new workspace
    /// rather than from the creation result, so the core leaves no unwiped
    /// copy of it (spec 002).
    ///
    /// - Returns: The open workspace, the Vault Key for the synced iCloud
    ///   Keychain item (joining another device), and the recovery code to
    ///   show the owner exactly once.
    public static func createLibrary(
        folder: String,
        key: Data,
        deviceLabel: String? = nil
    ) async throws -> (workspace: BregaWorkspace, vaultKey: Data, recoveryCode: String) {
        let (result, code) = try await performStatic {
            let created = try BregaFFI.createLibrary(folder: folder, key: key, deviceLabel: deviceLabel)
            guard let code = created.workspace.takeNewRecoveryCode() else {
                throw BregaError.InvalidState(message: "the new library's recovery code is missing")
            }
            return (created, code)
        }
        return (BregaWorkspace(handle: result.workspace, path: folder), result.vaultKey, code)
    }

    /// Open the library in `folder` with this device's key. Never creates,
    /// resets or replaces anything: a library that can't be opened throws
    /// ``BregaError/Refused(reason:)``, a missing one
    /// ``BregaError/VaultNotFound``.
    public static func openLibrary(folder: String, key: Data) async throws -> BregaWorkspace {
        let handle = try await performStatic { try BregaFFI.openLibrary(folder: folder, key: key) }
        return BregaWorkspace(handle: handle, path: folder)
    }

    /// Erase the library in `folder`, after the owner confirmed: its files,
    /// then the folder. Close it first. Returns whether one was there.
    @discardableResult
    public static func eraseLibrary(folder: String) async throws -> Bool {
        try await performStatic { try BregaFFI.eraseLibrary(folder: folder) }
    }

    /// Erase the vault package an earlier build left at `path`, after the
    /// owner confirmed. Returns whether one was there.
    @discardableResult
    public static func eraseEarlierBuild(path: String) async throws -> Bool {
        try await performStatic { try BregaFFI.eraseEarlierBuild(path: path) }
    }

    // MARK: - iCloud vault (ADR-024)

    /// The id of the vault whose sealed `header-k` this Vault Key opens.
    /// Throws ``BregaError/InvalidCredentials`` if it doesn't open it.
    public static func sealedHeaderVaultId(sealedHeaderK: Data, vaultKey: Data) async throws -> String {
        try await performStatic {
            try BregaFFI.sealedHeaderVaultId(sealedHeaderK: sealedHeaderK, vaultKey: vaultKey)
        }
    }

    /// Join the vault in iCloud as a new library in `folder`, with this
    /// device's new library `key` and the synced Vault Key. The library
    /// starts empty and pushes nothing until it has pulled the whole feed.
    public static func joinLibrary(
        folder: String,
        key: Data,
        sealedHeaderK: Data,
        vaultKey: Data,
        deviceLabel: String? = nil
    ) async throws -> BregaWorkspace {
        let handle = try await performStatic {
            try BregaFFI.joinLibraryWithKey(
                folder: folder, key: key, sealedHeaderK: sealedHeaderK, vaultKey: vaultKey,
                deviceLabel: deviceLabel
            )
        }
        return BregaWorkspace(handle: handle, path: folder)
    }

    /// Join the vault in iCloud as a new library in `folder` with its
    /// recovery code, returning the Vault Key for the synced Keychain item.
    public static func joinLibrary(
        folder: String,
        key: Data,
        sealedHeaderR: Data,
        recoveryCode: String,
        deviceLabel: String? = nil
    ) async throws -> (workspace: BregaWorkspace, vaultKey: Data) {
        let result = try await performStatic {
            try BregaFFI.joinLibraryWithCode(
                folder: folder, key: key, sealedHeaderR: sealedHeaderR, recoveryCode: recoveryCode,
                deviceLabel: deviceLabel
            )
        }
        return (BregaWorkspace(handle: result.workspace, path: folder), result.vaultKey)
    }

    /// Read a backup file's vault id and date without unlocking it (not
    /// authenticated: only for choosing a key and showing the user).
    public static func backupSummary(path: String) async throws -> BregaBackupSummary {
        try await performStatic { try BregaFFI.backupSummary(backupPath: path) }
    }

    /// Restore an encrypted backup into a new library in `folder` with this
    /// device's new library `key` and the recovery code current when the
    /// backup was made. Returns the Vault Key for the synced Keychain item.
    public static func restoreLibraryBackup(
        from backupPath: String,
        folder: String,
        key: Data,
        recoveryCode: String
    ) async throws -> (workspace: BregaWorkspace, vaultKey: Data) {
        let result = try await performStatic {
            try BregaFFI.restoreLibraryBackup(
                backupPath: backupPath, folder: folder, key: key, recoveryCode: recoveryCode
            )
        }
        return (BregaWorkspace(handle: result.workspace, path: folder), result.vaultKey)
    }

    /// Restore an encrypted backup into a new library with the Vault Key
    /// (e.g. from iCloud Keychain); as
    /// ``restoreLibraryBackup(from:folder:key:recoveryCode:)``.
    public static func restoreLibraryBackup(
        from backupPath: String,
        folder: String,
        key: Data,
        vaultKey: Data
    ) async throws -> BregaWorkspace {
        let handle = try await performStatic {
            try BregaFFI.restoreLibraryBackupWithKey(
                backupPath: backupPath, folder: folder, key: key, vaultKey: vaultKey
            )
        }
        return BregaWorkspace(handle: handle, path: folder)
    }

    /// Start the accepter side of a device-pairing handshake.
    public static func beginPairingAccept() async throws -> BregaPairingAcceptSession {
        let handle = try await performStatic {
            try BregaFFI.beginPairingAccept()
        }
        return BregaPairingAcceptSession(handle: handle)
    }

    /// Replace the recovery code; the old one stops working. Show the
    /// returned code to the user once.
    public func resetRecoveryCode() async throws -> String {
        try await perform { try $0.resetRecoveryCode() }
    }

    /// Seal this vault's header for iCloud with its current recovery code
    /// (`header-r`) and its Vault Key (`header-k`). Throws
    /// ``BregaError/InvalidCredentials`` if the code isn't this vault's.
    public func sealICloudHeaders(recoveryCode: String) async throws -> BregaSealedHeaders {
        try await perform { try $0.sealIcloudHeaders(recoveryCode: recoveryCode) }
    }

    /// This vault's header sealed under its Vault Key only (`header-k`).
    public func sealICloudHeaderKey() async throws -> Data {
        try await perform { try $0.sealIcloudHeaderKey() }
    }

    /// Adopt the recovery slot from another device's `header-k` after it
    /// reset the code. Returns whether this vault's slot changed.
    public func adoptHeader(_ sealedHeaderK: Data) async throws -> Bool {
        try await perform { try $0.adoptHeader(sealedHeaderK: sealedHeaderK) }
    }

    /// An opaque 16-byte tag for this vault, to tell whether iCloud holds it.
    public func vaultTag() async throws -> Data {
        try await perform { try $0.vaultTag() }
    }

    /// Lock the workspace, zeroing key material.
    ///
    /// After this call, all other methods will throw ``BregaError/locked``.
    public func lock() async throws {
        try await perform { try $0.lock() }
    }

    // MARK: - Sync / pairing

    /// Read local sync metadata needed by platform transports.
    public func syncDeviceInfo() async throws -> BregaSyncDeviceInfo {
        try await perform { try $0.syncDeviceInfo() }
    }

    /// Persist the sync server URL for this vault.
    public func setSyncServerURL(_ url: String) async throws {
        try await perform { try $0.syncSetServerUrl(url: url) }
    }

    /// Persist the device label used during remote registration.
    public func setSyncDeviceLabel(_ label: String) async throws {
        try await perform { try $0.syncSetDeviceLabel(label: label) }
    }

    /// Persist the server pull cursor after a successful pull page.
    public func setSyncPullCursor(_ cursor: UInt64) async throws {
        try await perform { try $0.syncSetPullCursor(cursor: cursor) }
    }

    /// Diff local state and return transport-ready event frames.
    public func collectSyncLocalChanges() async throws -> [BregaSyncEventFrame] {
        try await perform { try $0.syncCollectLocalChanges() }
    }

    /// Decode transport frames and ingest the contained remote events.
    public func ingestSyncFrames(_ frames: [Data]) async throws -> BregaSyncIngestSummary {
        try await perform { try $0.syncIngestEventFrames(frames: frames) }
    }

    /// List unresolved sync conflicts for review in the UI.
    public func listSyncConflicts() async throws -> [BregaSyncConflict] {
        try await perform { try $0.syncListConflicts() }
    }

    /// Mark a sync conflict resolved.
    public func resolveSyncConflict(id: String) async throws -> Bool {
        try await perform { try $0.syncResolveConflict(id: id) }
    }

    // MARK: - Sync transport (#242)

    /// The transport cursor after the last applied page; `nil` before the
    /// first pull.
    public func syncCursor() async throws -> Data? {
        try await perform { try $0.syncCursor() }
    }

    /// Apply a pulled page of opaque blobs and store `cursor`. Local edits
    /// are captured first; nothing is skipped (a bad blob fails the page).
    public func applySyncPulled(
        _ blobs: [Data], cursor: Data, hasMore: Bool
    ) async throws -> BregaSyncIngestSummary {
        try await perform { try $0.syncApplyPulled(blobs: blobs, cursor: cursor, more: hasMore) }
    }

    /// Up to `maxBlobs` blobs of pending changes, in push order. Pass
    /// `collect: true` on the first call of a round.
    public func syncOutbound(collect: Bool, maxBlobs: UInt32) async throws -> BregaSyncOutbound {
        try await perform { try $0.syncOutbound(collect: collect, maxBlobs: maxBlobs) }
    }

    /// Start over against a feed that doesn't hold this vault's history
    /// (deleted, recreated, or just claimed): relay every event and pull the
    /// whole feed before pushing.
    public func resetSyncFeed() async throws {
        try await perform { try $0.syncFeedReset() }
    }

    /// Record that the transport stored a blob.
    public func markSyncPushed(_ mark: BregaSyncPushMark) async throws {
        try await perform { try $0.syncMarkPushed(mark: mark) }
    }

    /// Start the inviter side of a device-pairing handshake.
    public func beginPairingInvite(serverURL: String) async throws -> BregaPairingInviteSession {
        let handle = try await perform {
            try $0.beginPairingInvite(serverUrl: serverURL)
        }
        return BregaPairingInviteSession(handle: handle)
    }

    // MARK: - Tasks

    /// Add a new task.
    public func addTask(_ input: BregaNewTask) async throws -> BregaTask {
        try await perform { try $0.addTask(input: input) }
    }

    /// Fetch a task by its short ID, or `nil` if none exists.
    public func getTask(sid: UInt32) async throws -> BregaTask? {
        try await perform { try $0.getTask(sid: sid) }
    }

    /// List all non-deleted tasks, ordered by urgency.
    public func listTasks() async throws -> [BregaTask] {
        try await perform { try $0.listTasks() }
    }

    /// Apply a patch to the task with the given short ID.
    public func modifyTask(sid: UInt32, patch: BregaTaskPatch) async throws -> BregaTask {
        try await perform { try $0.modifyTask(sid: sid, patch: patch) }
    }

    /// Mark a task as done.
    public func completeTask(sid: UInt32) async throws -> BregaTask {
        try await perform { try $0.completeTask(sid: sid) }
    }

    /// Mark a task as cancelled.
    public func cancelTask(sid: UInt32) async throws -> BregaTask {
        try await perform { try $0.cancelTask(sid: sid) }
    }

    /// Soft-delete a task.
    public func deleteTask(sid: UInt32) async throws {
        try await perform { try $0.deleteTask(sid: sid) }
    }

    // MARK: - Projects

    /// Add a new project.
    public func addProject(_ input: BregaNewProject) async throws -> BregaProject {
        try await perform { try $0.addProject(input: input) }
    }

    /// Fetch a project by its short ID, or `nil` if none exists.
    public func getProject(sid: UInt32) async throws -> BregaProject? {
        try await perform { try $0.getProject(sid: sid) }
    }

    /// List all projects.
    public func listProjects() async throws -> [BregaProject] {
        try await perform { try $0.listProjects() }
    }

    // MARK: - Areas

    /// Add a new area.
    public func addArea(_ input: BregaNewArea) async throws -> BregaArea {
        try await perform { try $0.addArea(input: input) }
    }

    /// List all areas.
    public func listAreas() async throws -> [BregaArea] {
        try await perform { try $0.listAreas() }
    }

    /// Get one area by UUID (archived areas included).
    public func getArea(id: String) async throws -> BregaArea? {
        try await perform { try $0.getArea(id: id) }
    }

    /// Rename, recolor, or set/clear an area's weekly budget.
    public func updateArea(id: String, patch: BregaAreaPatch) async throws -> BregaArea {
        try await perform { try $0.updateArea(id: id, patch: patch) }
    }

    /// Archive an area.
    public func archiveArea(id: String) async throws {
        try await perform { try $0.archiveArea(id: id) }
    }

    // MARK: - Weekly Review

    /// Compute the Weekly Review. Build `week` with
    /// ``BregaReviewWeek/containing(_:calendar:)``.
    public func weeklyReview(_ week: BregaReviewWeek) async throws -> BregaWeeklyReview {
        try await perform { try $0.weeklyReview(week: week) }
    }

    // MARK: - Tags

    /// List all tags.
    public func listTags() async throws -> [BregaTag] {
        try await perform { try $0.listTags() }
    }

    // MARK: - Time blocks

    /// Start a running timer. Any running timer is stopped first, so at
    /// most one runs.
    public func startTimer(_ input: BregaNewTimeBlock) async throws -> BregaTimeBlock {
        try await perform { try $0.startTimer(input: input) }
    }

    /// Tracked time per task, per area, and overall in `window`. Build it
    /// with ``BregaTimeWindow/day(containing:calendar:)`` or
    /// ``BregaTimeWindow/week(containing:calendar:)``.
    public func timeTotals(_ window: BregaTimeWindow) async throws -> BregaTimeTotals {
        try await perform { try $0.timeTotals(window: window) }
    }

    /// All time tracked on a task, a running timer counting up to `now`.
    public func taskTrackedSeconds(taskSid: UInt32, now: Date = Date()) async throws -> UInt64 {
        let instant = ISO8601DateFormatter()
        instant.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try await perform { try $0.taskTrackedSeconds(taskSid: taskSid, now: instant.string(from: now)) }
    }

    /// Stop the time block with the given short ID.
    public func stopTimer(sid: UInt32) async throws -> BregaTimeBlock {
        try await perform { try $0.stopTimer(sid: sid) }
    }

    /// The currently running time block, if any.
    public func currentTimer() async throws -> BregaTimeBlock? {
        try await perform { try $0.currentTimer() }
    }

    /// Resume tracking by starting a block from the most recent one.
    public func resumeTimer() async throws -> BregaTimeBlock {
        try await perform { try $0.resumeTimer() }
    }

    /// List all time blocks.
    public func listTimeBlocks() async throws -> [BregaTimeBlock] {
        try await perform { try $0.listTimeBlocks() }
    }

    // MARK: - Focus sessions

    /// Write an encrypted backup of the whole vault to `path`.
    public func createBackup(to path: String) async throws -> BregaBackupWritten {
        try await perform { try $0.createBackup(backupPath: path) }
    }

    /// Set the device's UTC offset, the local day for focus habit credit.
    /// Call on unlock and whenever the app becomes active.
    public func setUTCOffset(_ timeZone: TimeZone = .current, at date: Date = Date()) async throws {
        let seconds = Int32(timeZone.secondsFromGMT(for: date))
        try await perform { try $0.setUtcOffset(seconds: seconds) }
    }

    /// Start a focus session, stopping any running timer or other focus
    /// session first (their time is credited).
    public func startFocus(_ input: BregaNewFocusSession) async throws -> BregaFocusSession {
        try await perform { try $0.startFocus(input: input) }
    }

    /// The active focus session, if any, brought up to now first: a work
    /// interval that ran out completes at its deadline and is credited.
    public func focusStatus() async throws -> BregaFocusSession? {
        try await perform { try $0.focusStatus() }
    }

    /// Complete the current work cycle of a focus session.
    public func completeFocusCycle(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.completeFocusCycle(sid: sid) }
    }

    /// Skip the current break of a focus session.
    public func skipFocusBreak(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.skipFocusBreak(sid: sid) }
    }

    /// Pause a focus session.
    public func pauseFocus(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.pauseFocus(sid: sid) }
    }

    /// Resume a paused focus session.
    public func resumeFocus(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.resumeFocus(sid: sid) }
    }

    /// Abort a focus session before its planned cycles complete.
    public func abortFocus(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.abortFocus(sid: sid) }
    }

    /// Finish a focus session, logging completed cycles.
    public func finishFocus(sid: UInt32) async throws -> BregaFocusSession {
        try await perform { try $0.finishFocus(sid: sid) }
    }

    // MARK: - Habits

    /// Add a new habit.
    public func addHabit(_ input: BregaNewHabit) async throws -> BregaHabit {
        try await perform { try $0.addHabit(input: input) }
    }

    /// Fetch a habit by its short ID, or `nil` if none exists.
    public func getHabit(sid: UInt32) async throws -> BregaHabit? {
        try await perform { try $0.getHabit(sid: sid) }
    }

    /// List all active (non-archived) habits.
    public func listHabits() async throws -> [BregaHabit] {
        try await perform { try $0.listHabits() }
    }

    /// Log a habit entry (completion or slip).
    public func logHabit(
        habitSid: UInt32,
        amount: String,
        notes: String?,
        slip: Bool
    ) async throws -> BregaHabitEntry {
        try await perform {
            try $0.logHabit(habitSid: habitSid, amount: amount, notes: notes, slip: slip)
        }
    }

    /// Archive a habit by its short ID.
    public func archiveHabit(sid: UInt32) async throws {
        try await perform { try $0.archiveHabit(sid: sid) }
    }

    /// Every active habit as of the local day `today` (`YYYY-MM-DD`).
    public func habitOverview(today: String) async throws -> [BregaHabitStatus] {
        try await perform { try $0.habitOverview(today: today) }
    }

    /// One habit as of the local day `today` (`YYYY-MM-DD`).
    public func habitStatus(sid: UInt32, today: String) async throws -> BregaHabitStatus {
        try await perform { try $0.habitStatus(sid: sid, today: today) }
    }

    /// Mark a daily habit done on the local day `day` (once per day).
    public func logHabitDay(sid: UInt32, day: String) async throws -> BregaHabitStatus {
        try await perform { try $0.logHabitDay(sid: sid, day: day) }
    }

    /// Undo the local day `day` for a habit.
    public func undoHabitDay(sid: UInt32, day: String) async throws -> BregaHabitStatus {
        try await perform { try $0.undoHabitDay(sid: sid, day: day) }
    }

    /// Opt a habit to build in or out of focus credit (at most once a day).
    public func setHabitFocusCredit(sid: UInt32, enabled: Bool) async throws -> BregaHabit {
        try await perform { try $0.setHabitFocusCredit(sid: sid, enabled: enabled) }
    }
}

/// Wrapper around the inviter side of a device-pairing handshake.
public final class BregaPairingInviteSession: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.brega.pairing.invite",
        qos: .userInitiated
    )
    private let handle: PairingInviteSession

    init(handle: PairingInviteSession) {
        self.handle = handle
    }

    private func perform<T>(
        _ body: @escaping (PairingInviteSession) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try body(self.handle))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Pairing invite details to encode as QR/text on the existing device.
    public func invite() async throws -> BregaPairingInvite {
        try await perform { $0.invite() }
    }

    /// Finalize the inviter half of pairing and build the onboarding blob.
    public func buildOnboardingBlob(
        peerPubkeyHex: String,
        peerFingerprintHex: String,
        targetDeviceIdHex: String
    ) async throws -> Data {
        try await perform {
            try $0.buildOnboardingBlob(
                peerPubkeyHex: peerPubkeyHex,
                peerFingerprintHex: peerFingerprintHex,
                targetDeviceIdHex: targetDeviceIdHex
            )
        }
    }
}

/// Wrapper around the accepter side of a device-pairing handshake.
public final class BregaPairingAcceptSession: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.brega.pairing.accept",
        qos: .userInitiated
    )
    private let handle: PairingAcceptSession

    init(handle: PairingAcceptSession) {
        self.handle = handle
    }

    private func perform<T>(
        _ body: @escaping (PairingAcceptSession) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do {
                    continuation.resume(returning: try body(self.handle))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Values that must be relayed to the existing device during pairing.
    public func details() async throws -> BregaPairingAcceptorInfo {
        try await perform { try $0.details() }
    }

    /// Complete onboarding, create the paired vault locally, and return
    /// an unlocked workspace ready for sync registration/pull.
    public func completeOnboarding(
        path: String,
        password: Data,
        secretKey: String,
        invite: BregaPairingInvite,
        blob: Data,
        deviceLabel: String?
    ) async throws -> BregaWorkspace {
        let handle = try await perform {
            try $0.completeOnboarding(
                path: path,
                password: password,
                secretKey: secretKey,
                invite: invite,
                blob: blob,
                deviceLabel: deviceLabel
            )
        }
        return BregaWorkspace(handle: handle, path: path)
    }
}
