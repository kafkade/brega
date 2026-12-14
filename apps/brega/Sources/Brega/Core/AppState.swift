import CryptoKit
import SwiftUI
import BregaSwift

/// App-wide observable state: vault lifecycle (onboarding, unlock, recovery)
/// and navigation.
///
/// Unlock model (ADR-022): the vault key lives in the Keychain
/// (``VaultKeyStore``); the recovery code, shown once at creation, opens the
/// vault on a device without the key. There is no password. Keychain items
/// are named by vault id. One instance per scene; the Mac app has a single
/// window so the lifecycle isn't duplicated.
@Observable
@MainActor
final class AppState {

    /// Which lifecycle screen to show.
    enum Phase: Equatable, Sendable {
        /// No vault yet: create one or recover an existing one.
        case welcome
        /// A vault and a key on this device (or in iCloud Keychain).
        case locked
        /// A vault but no usable key here: enter the recovery code.
        case recover
        /// Unlocked; the main UI.
        case unlocked
    }

    private(set) var phase: Phase = .welcome
    /// A vault operation is in flight.
    private(set) var isBusy = false
    /// Last error to show on the current screen.
    var errorMessage: String?
    /// A recovery code the user must confirm before continuing. While set,
    /// the recovery-code screen covers everything else.
    private(set) var pendingRecoveryCode: String?
    /// Why the key could not be stored in the Keychain (e.g. an unsigned
    /// build, or Touch ID not set up): the recovery code is then the only way
    /// back in. `nil` when it was stored.
    private(set) var keyNotStoredReason: String?
    var keyNotStored: Bool { keyNotStoredReason != nil }

    /// The task editor sheet to show, if any.
    var taskEditor: TaskEditorRequest?

    /// A failed task or area action to show as an alert.
    var actionError: String?

    /// Bumped after any data change so open lists reload.
    private(set) var dataVersion = 0

    /// The device's local calendar day, for habits. Updated when the app
    /// becomes active, at midnight, and when the time zone changes.
    private(set) var today = Day.today()

    /// Record that data changed: open lists reload, and focus alerts follow
    /// the session (e.g. completing a task that stopped its focus).
    func dataDidChange() {
        dataVersion &+= 1
        sync?.localDataChanged()
        Task { await refreshFocus() }
    }

    // MARK: - Sync

    /// Syncs this vault with the other devices; `nil` without a transport
    /// (unsigned builds have no iCloud; see `apps/brega/README.md`).
    let sync: SyncCoordinator?
    private let syncTransport: (any SyncTransport)?
    /// The vault in iCloud (ADR-024); `nil` without iCloud.
    private let directory: VaultDirectory?
    private let syncDatabase: (any SyncDatabase)?

    /// Another device's changes were applied: reload what's on screen and
    /// follow the focus session. Not a local change, so it doesn't sync again
    /// (writes the focus refresh makes go out in the same round).
    private func remoteDataDidChange() async {
        dataVersion &+= 1
        await refreshFocus()
    }

    // MARK: - Focus

    /// The active focus session as last read (reconciled by the core).
    private(set) var activeFocus: FocusSessionItem?
    /// Notifications are off, so focus can't alert when a phase ends.
    private(set) var focusAlertsDenied = false
    /// Scheduling the end-of-phase alert failed.
    private(set) var focusAlertsFailed = false
    private let alertCenter: any FocusAlertCenter
    /// The latest focus refresh; each waits for the one before it, so
    /// alerts are replaced in order and the last read wins.
    private var focusRefresh: Task<Void, Never>?
    /// Wakes at the end of the running work interval, wherever the user is.
    private var focusDeadline: Task<Void, Never>?

    /// New focus sessions plan this many work intervals.
    static let defaultFocusCycles: UInt32 = 1

    /// Start focus (optionally on a task). Asks for notification permission
    /// first; focus starts either way.
    @discardableResult
    func startFocus(taskId: String?, cycles: UInt32 = AppState.defaultFocusCycles) async throws -> FocusSessionItem {
        focusAlertsDenied = await !alertCenter.authorize()
        let session = try await client.startFocus(taskId: taskId, cycles: cycles)
        dataVersion &+= 1
        sync?.localDataChanged()
        // Arm the end alert before reporting the session started.
        await refreshFocus()
        return session
    }

    /// Read the active session (the core credits work that ran out
    /// meanwhile), schedule or cancel its alerts to match, and wake at the
    /// end of a running work interval.
    func refreshFocus() async {
        let previous = focusRefresh
        let refresh = Task { @MainActor in
            await previous?.value
            await self.performFocusRefresh()
        }
        focusRefresh = refresh
        await refresh.value
    }

    private func performFocusRefresh() async {
        guard phase == .unlocked else { return }
        let session: FocusSessionItem?
        do {
            session = try await client.focusStatus()
        } catch {
            // Unknown state: leave the scheduled alerts as they are and try
            // again shortly, so a missed read doesn't skip the deadline.
            focusDeadline?.cancel()
            focusDeadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                await self.refreshFocus()
            }
            return
        }
        activeFocus = session
        do {
            try await alertCenter.replace(ids: FocusAlerts.all, with: FocusAlerts.plan(for: session, now: Date()))
            focusAlertsFailed = false
        } catch {
            focusAlertsFailed = true
        }
        wakeAtDeadline(of: session)
    }

    /// At the end of a running work interval, read the session again (the
    /// core logs the interval at its deadline) and reload what's on screen.
    private func wakeAtDeadline(of session: FocusSessionItem?) {
        focusDeadline?.cancel()
        guard let session, session.state == .working, let end = session.phaseEndsAt else { return }
        focusDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            await self.refreshFocus()
            self.dataVersion &+= 1
            // The core logged the interval: a local change.
            self.sync?.localDataChanged()
        }
    }

    /// The app came to the front (or was unlocked): pick up the time zone,
    /// reconcile focus, and reload what's on screen.
    func becameActive() async {
        today = .today()
        guard phase == .unlocked else { return }
        try? await client.updateTimeZone()
        await refreshFocus()
        dataVersion &+= 1
        sync?.syncSoon()
    }

    /// Open the editor for a new task, prefilled for the list being viewed.
    func newTask(in filter: TaskFilter?) {
        var draft = TaskDraft()
        switch filter {
        case .today?: draft.plannedDay = .today()
        case .upcoming?: draft.plannedDay = Day.today().adding(days: 1)
        case .area(let id)?: draft.areaId = id
        default: break
        }
        taskEditor = .new(draft)
    }

    /// The active core client; a locked sentinel until unlocked.
    var client: any CoreClient = LockedCoreClient()

    private var workspace: BregaWorkspace?
    /// Workspace opened during creation, entered once the code is confirmed.
    private var pendingWorkspace: BregaWorkspace?

    let vaultPath: String
    /// The local vault's id (from its header), which names its Keychain items.
    private(set) var vaultId: String?
    private let keyStore: any VaultKeyStore
    private let presence: any UserPresenceCheck
    private let defaults: UserDefaults

    /// Set when the user locks manually; suppresses the automatic unlock
    /// prompt until the next launch.
    var didExplicitlyLock = false
    /// Whether the automatic unlock prompt already ran for this lock screen.
    var didAttemptAutoUnlock = false

    // MARK: - Navigation state

    var selectedSidebarItem: SidebarItem = .today
    var selectedTaskId: String?
    var selectedTaskIds: Set<String> = []

    // MARK: - Biometric info

    var biometricType: BiometricService.BiometricType { BiometricService.currentType() }

    /// How this device unlocks the vault, for display.
    var unlockMethodLabel: String {
        biometricType == .none ? "Device password" : biometricType.label
    }

    var hasSyncedKey: Bool { vaultId.map { keyStore.hasSyncedKey(vaultId: $0) } ?? false }

    /// Whether this device stores the vault key. Without it the recovery code
    /// is the only way in, so the app never rotates the code.
    var hasStoredKey: Bool {
        guard let id = vaultId else { return false }
        return keyStore.hasDeviceKey(vaultId: id) || keyStore.hasSyncedKey(vaultId: id)
    }

    // MARK: - Init

    init(
        vaultPath: String = VaultLocation.vaultPath(),
        keyStore: any VaultKeyStore = KeychainVaultKeyStore(),
        presence: any UserPresenceCheck = SystemUserPresenceCheck(),
        defaults: UserDefaults = .standard,
        alertCenter: any FocusAlertCenter = SystemFocusAlertCenter(),
        syncTransport: (any SyncTransport)? = nil,
        syncDatabase: (any SyncDatabase)? = nil,
        syncDebounce: Duration = .seconds(2)
    ) {
        self.vaultPath = vaultPath
        self.keyStore = keyStore
        self.presence = presence
        self.defaults = defaults
        self.alertCenter = alertCenter
        self.syncDatabase = syncDatabase
        self.directory = syncDatabase.map { VaultDirectory(database: $0) }
        let transport = syncTransport ?? syncDatabase.map { CloudKitSyncTransport(database: $0) }
        self.syncTransport = transport
        self.sync = transport.map { SyncCoordinator(transport: $0, debounce: syncDebounce) }
        // A join that didn't finish never became the vault (FR-005).
        try? FileManager.default.removeItem(atPath: joiningPath)
        refreshPhase()
        sync?.onRemoteChanges = { [weak self] in await self?.remoteDataDidChange() }
        if directory != nil {
            sync?.beforeRound = { [weak self] ws in try await self?.checkICloudVault(ws) }
            sync?.onFeedMissing = { [weak self] in try await self?.claimICloud() }
            sync?.afterRound = { [weak self] ws in await self?.maintainICloudHeaders(ws) }
        }
    }

    /// Build the state for this launch. `-uiTesting` uses an in-memory key
    /// store and a fresh vault location.
    static func forLaunch() -> AppState {
        guard ProcessInfo.processInfo.arguments.contains("-uiTesting") else {
            return AppState()
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-ui-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return AppState(
            vaultPath: dir.appendingPathComponent("ui.bregavault").path,
            keyStore: InMemoryVaultKeyStore(),
            presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-ui-\(UUID().uuidString)") ?? .standard,
            alertCenter: SilentFocusAlertCenter(),
            syncDatabase: Self.uiTestingSyncDatabase()
        )
    }

    /// `-uiTestingICloud`: an empty in-memory iCloud zone (debug builds).
    private static func uiTestingSyncDatabase() -> (any SyncDatabase)? {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-uiTestingICloud") ? InMemorySyncDatabase() : nil
        #else
        nil
        #endif
    }

    private var vaultExists: Bool {
        FileManager.default.fileExists(atPath: vaultPath)
    }

    /// Recompute the lifecycle phase from what is on disk and in the Keychain.
    func refreshPhase() {
        guard phase != .unlocked, pendingRecoveryCode == nil else { return }
        guard vaultExists else {
            vaultId = nil
            phase = .welcome
            return
        }
        do {
            let id = try vaultInfo(path: vaultPath).vaultId
            vaultId = id
            phase = keyStore.hasDeviceKey(vaultId: id) || keyStore.hasSyncedKey(vaultId: id)
                ? .locked : .recover
        } catch {
            vaultId = nil
            phase = .recover
            errorMessage = Self.describe(error)
        }
    }

    // MARK: - Create

    /// Whether creating a vault needs confirmation: iCloud may already hold
    /// one (it does, or it couldn't be checked) (FR-002).
    var createNeedsConfirmation: Bool {
        guard directory != nil else { return false }
        return iCloudCheck != .empty
    }

    /// Create a new vault, store its key, and show the recovery code. With
    /// iCloud, refuses unless iCloud holds no vault or the owner confirmed.
    func createVault(confirmed: Bool = false) async {
        guard confirmed || !createNeedsConfirmation else {
            errorMessage = "Check iCloud for your vault first, or confirm creating a new one."
            return
        }
        await run {
            let created = try await BregaWorkspace.createVault(
                path: vaultPath, deviceLabel: Self.deviceLabel
            )
            let id = try await BregaWorkspace.vaultInfo(path: vaultPath).vaultId
            vaultId = id
            storeKey(created.vaultKey, vaultId: id)
            recoveryPending = true
            await sealForICloud(created.workspace, code: created.recoveryCode)
            pendingWorkspace = created.workspace
            pendingRecoveryCode = created.recoveryCode
        }
    }

    // MARK: - Recovery code confirmation

    /// Confirm the shown recovery code by its last group. Returns whether it
    /// matched; on a match the app continues (into the vault, or back to it).
    @discardableResult
    func confirmRecoveryCode(typed: String) async -> Bool {
        guard let code = pendingRecoveryCode,
              RecoveryCodeConfirmation.matches(code: code, typed: typed)
        else { return false }
        recoveryPending = false
        pendingRecoveryCode = nil
        if let pending = pendingWorkspace {
            pendingWorkspace = nil
            await enter(pending)
        }
        return true
    }

    /// Replace the recovery code (Settings). The new code must be confirmed.
    func resetRecoveryCode() async {
        guard let session = workspace, hasStoredKey else { return }
        await run {
            // Marked first: if this session ends before the user confirms,
            // the next unlock issues a fresh code.
            recoveryPending = true
            let code = try await session.resetRecoveryCode()
            await sealForICloud(session, code: code)
            // Don't reveal a code if the vault was locked meanwhile.
            guard phase == .unlocked, workspace === session else { return }
            pendingRecoveryCode = code
        }
    }

    // MARK: - Unlock

    /// Unlock with the key on this device (biometric / password prompt), or
    /// with the iCloud-synced key after a user-presence check. Cancelling
    /// leaves the vault locked. Stored keys are never deleted here.
    func unlock() async {
        guard !isBusy else { return }
        guard let id = vaultId else {
            refreshPhase()
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            var fromSynced = false
            let key: Data
            do {
                guard keyStore.hasDeviceKey(vaultId: id) else { throw VaultKeyError.notFound }
                key = try keyStore.loadDeviceKey(vaultId: id, reason: "Unlock your brega vault")
            } catch VaultKeyError.notFound {
                guard keyStore.hasSyncedKey(vaultId: id) else { throw VaultKeyError.notFound }
                try await presence.authenticate(reason: "Unlock your brega vault")
                key = try keyStore.loadSyncedKey(vaultId: id)
                fromSynced = true
            }
            let ws = try await BregaWorkspace.open(path: vaultPath, vaultKey: key)
            if fromSynced {
                // It opened this vault: keep a biometric-gated copy for
                // everyday unlock on this device.
                try? keyStore.saveDeviceCopy(key, vaultId: id)
            }
            await afterOpen(ws)
        } catch VaultKeyError.cancelled {
            // Stay locked without an error.
        } catch VaultKeyError.notFound {
            phase = .recover
            errorMessage = "This device doesn't have the vault key. Enter your recovery code."
        } catch let error as BregaError where error == .InvalidCredentials {
            phase = .recover
            errorMessage = "The stored key didn't open this vault. Enter your recovery code."
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    // MARK: - Recover

    /// Open the vault with its recovery code and store its key on this device.
    func recover(code: String) async {
        await run {
            let recovered = try await BregaWorkspace.recover(path: vaultPath, recoveryCode: code)
            let id = try await BregaWorkspace.vaultInfo(path: vaultPath).vaultId
            vaultId = id
            // The code opened the vault, so this key is right: replace any
            // stored copies.
            storeKey(recovered.vaultKey, vaultId: id)
            await afterOpen(recovered.workspace)
        }
    }

    // MARK: - Backup (R-09)

    /// When this device last saved a backup of the vault.
    var lastBackupDate: Date? {
        vaultId.flatMap { defaults.object(forKey: "lastBackup:\($0)") as? Date }
    }

    /// Write an encrypted backup to a temporary file for the user to save
    /// (e.g. to Files). Returns its URL; call ``backupSaved(_:)`` after.
    func makeBackup() async -> URL? {
        guard let session = workspace else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.backupFileName(for: Date()))
        do {
            _ = try await session.createBackup(to: url.path)
            return url
        } catch {
            errorMessage = Self.describe(error)
            return nil
        }
    }

    /// The backup at `url` was saved (or not); remove the temporary file.
    func backupSaved(_ url: URL, saved: Bool) {
        try? FileManager.default.removeItem(at: url)
        if saved, let id = vaultId {
            defaults.set(Date(), forKey: "lastBackup:\(id)")
        }
    }

    /// `brega-2026-12-01.bregabak`
    static func backupFileName(for date: Date) -> String {
        "brega-\(Day(date).description).bregabak"
    }

    /// A backup file the user picked, ready to restore.
    struct BackupCandidate: Equatable {
        /// A private copy of the picked file.
        let url: URL
        let createdAt: Date?
        let vaultId: String
        /// This device has that vault's key from iCloud Keychain: no code
        /// needed.
        let hasSyncedKey: Bool
    }

    /// Copy a picked backup (from Files) and read what it is.
    func inspectBackup(at picked: URL) async -> BackupCandidate? {
        errorMessage = nil
        do {
            let scoped = picked.startAccessingSecurityScopedResource()
            defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("restore-\(UUID().uuidString).bregabak")
            try FileManager.default.copyItem(at: picked, to: copy)
            let summary = try await BregaWorkspace.backupSummary(path: copy.path)
            return BackupCandidate(
                url: copy,
                createdAt: BregaDate.parse(summary.createdAt),
                vaultId: summary.vaultId,
                hasSyncedKey: keyStore.hasSyncedKey(vaultId: summary.vaultId)
            )
        } catch {
            errorMessage = "That file isn't a brega backup."
            return nil
        }
    }

    /// Restore `candidate` as this device's vault, with the recovery code
    /// that was current when it was made, or (when `code` is `nil`) the key
    /// from iCloud Keychain after a device-owner check. Only when there is
    /// no vault here yet.
    func restoreBackup(_ candidate: BackupCandidate, code: String?) async {
        guard phase == .welcome, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let restored: (workspace: BregaWorkspace, vaultKey: Data)
            if let code {
                restored = try await BregaWorkspace.restoreBackup(
                    from: candidate.url.path, to: vaultPath, recoveryCode: code
                )
            } else {
                try await presence.authenticate(reason: "Restore your brega vault")
                let key = try keyStore.loadSyncedKey(vaultId: candidate.vaultId)
                restored = try await BregaWorkspace.restoreBackup(
                    from: candidate.url.path, to: vaultPath, vaultKey: key
                )
            }
            try? FileManager.default.removeItem(at: candidate.url)
            let id = try await BregaWorkspace.vaultInfo(path: vaultPath).vaultId
            vaultId = id
            storeKey(restored.vaultKey, vaultId: id)
            await afterOpen(restored.workspace)
        } catch VaultKeyError.cancelled {
            // Stay on the restore screen.
        } catch BregaError.InvalidCredentials {
            errorMessage = code == nil
                ? "The key in iCloud Keychain doesn't open this backup. Enter its recovery code."
                : "That recovery code doesn't open this backup. Use the code you had when it was made."
        } catch BregaError.InvalidInput {
            errorMessage = "Recovery codes have 26 letters and digits."
        } catch BregaError.InvalidState(let message) {
            errorMessage = message.contains("damaged")
                ? "The backup is damaged and can't be restored."
                : "A vault already exists on this device."
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    // MARK: - iCloud vault (spec 001, ADR-024)

    /// What first launch found in iCloud.
    enum ICloudCheck: Equatable {
        /// No iCloud in this build.
        case unavailable
        case checking
        /// iCloud holds no vault: creating one is safe.
        case empty
        /// iCloud holds a vault. `joinableVaultId`: this device has its key
        /// from iCloud Keychain, so it can join without the code.
        case found(RemoteVault, joinableVaultId: String?)
        case failed(String)
    }

    private(set) var iCloudCheck: ICloudCheck = .unavailable

    /// iCloud holds a different vault than this device's (D4): the owner
    /// chooses ``useICloudVault(code:)`` or ``keepLocalVault()``.
    private(set) var vaultConflict: RemoteVault?
    /// Replacing this vault needs the iCloud vault's recovery code: this
    /// device doesn't have its key from iCloud Keychain.
    private(set) var vaultConflictNeedsCode = false

    /// Whether a device without the synced key can recover this vault from
    /// iCloud with the recovery code (research R13). `nil` until known.
    private(set) var iCloudRecoveryReady: Bool?

    var hasICloud: Bool { directory != nil }

    private var joiningPath: String { vaultPath + ".joining" }

    /// Look for the vault in iCloud (first launch, no vault here).
    func checkICloud() async {
        guard let directory, phase == .welcome else { return }
        iCloudCheck = .checking
        do {
            guard let remote = try await directory.remoteVault() else {
                iCloudCheck = .empty
                return
            }
            iCloudCheck = .found(remote, joinableVaultId: await syncedKey(opening: remote.headerK)?.id)
        } catch {
            iCloudCheck = .failed(SyncCoordinator.reason(for: error).message)
        }
    }

    /// The synced key (iCloud Keychain) that opens `headerK`, read without a
    /// prompt; the caller asks for user presence before using it.
    private func syncedKey(opening headerK: Data?) async -> (id: String, key: Data)? {
        guard let headerK else { return nil }
        for id in keyStore.listSyncedVaultIds() {
            guard let key = try? keyStore.loadSyncedKey(vaultId: id) else { continue }
            let opened = try? await BregaWorkspace.sealedHeaderVaultId(sealedHeaderK: headerK, vaultKey: key)
            if opened == id { return (id, key) }
        }
        return nil
    }

    /// Open the vault in iCloud on this device with the key from iCloud
    /// Keychain, after a user-presence check (Story 1).
    func joinICloudVault() async {
        guard case .found(let remote, _) = iCloudCheck, let headerK = remote.headerK else { return }
        await run {
            guard let found = await syncedKey(opening: headerK) else {
                throw ICloudJoinError.noSyncedKey
            }
            try await presence.authenticate(reason: "Open your brega vault from iCloud")
            let ws = try await BregaWorkspace.join(
                path: joiningPath, sealedHeaderK: headerK, vaultKey: found.key, deviceLabel: Self.deviceLabel
            )
            try await finishJoin(ws, key: found.key, vaultId: found.id)
        }
    }

    /// Recover the vault in iCloud with its recovery code (Story 3).
    func recoverFromICloud(code: String) async {
        guard case .found(let remote, _) = iCloudCheck else { return }
        await run {
            guard let headerR = remote.headerR else { throw ICloudJoinError.recoveryNotSetUp }
            let joined = try await BregaWorkspace.join(
                path: joiningPath, sealedHeaderR: headerR, recoveryCode: code, deviceLabel: Self.deviceLabel
            )
            let id = try await BregaWorkspace.vaultInfo(path: joiningPath).vaultId
            try await finishJoin(joined.workspace, key: joined.vaultKey, vaultId: id)
        }
    }

    /// Pull the whole feed into the staging vault, then make it this
    /// device's vault and open it. Until the rename nothing looks like a
    /// vault here, so an interrupted join starts over (FR-005).
    private func finishJoin(_ staged: BregaWorkspace, key: Data, vaultId id: String) async throws {
        do {
            try await pullEverything(into: staged)
            try await staged.lock()
            try FileManager.default.moveItem(atPath: joiningPath, toPath: vaultPath)
        } catch {
            try? await staged.lock()
            try? FileManager.default.removeItem(atPath: joiningPath)
            throw error
        }
        let ws = try await BregaWorkspace.open(path: vaultPath, vaultKey: key)
        vaultId = id
        storeKey(key, vaultId: id)
        if let syncDatabase, let account = try? await syncDatabase.accountID() {
            defaults.set(Self.hash(account), forKey: "icloudAccount:\(id)")
        }
        iCloudCheck = .unavailable
        await enter(ws)
    }

    private func pullEverything(into ws: BregaWorkspace) async throws {
        guard let syncTransport else { return }
        var cursor = try await ws.syncCursor()
        while true {
            let page = try await syncTransport.pull(after: cursor)
            if page.feedReset { throw SyncTransportError.busy }
            _ = try await ws.applySyncPulled(page.blobs, cursor: page.cursor, hasMore: page.hasMore)
            cursor = page.cursor
            if !page.hasMore { return }
        }
    }

    enum ICloudJoinError: LocalizedError {
        case noSyncedKey
        case recoveryNotSetUp

        var errorDescription: String? {
            switch self {
            case .noSyncedKey:
                "This device doesn't have the key from iCloud Keychain. Recover with your code instead."
            case .recoveryNotSetUp:
                "iCloud recovery isn't set up for this vault yet. Open it on a device that has it, or restore a backup."
            }
        }
    }

    /// A header sealed with the current recovery code, kept until uploaded
    /// (ciphertext only).
    private func pendingHeaderR(_ id: String) -> Data? {
        defaults.data(forKey: "icloudHeaderR:\(id)")
    }

    /// Seal the header with a code just issued or entered, for upload.
    private func sealForICloud(_ ws: BregaWorkspace, code: String) async {
        guard directory != nil, let id = vaultId,
              let sealed = try? await ws.sealICloudHeaders(recoveryCode: code)
        else { return }
        defaults.set(sealed.recovery, forKey: "icloudHeaderR:\(id)")
        sync?.syncSoon()
    }

    /// Set up iCloud recovery for a vault created before iCloud sync: the
    /// owner enters the current code once (research R13). Returns whether
    /// the code was this vault's.
    @discardableResult
    func setUpICloudRecovery(code: String) async -> Bool {
        guard let ws = workspace, let id = vaultId else { return false }
        do {
            let sealed = try await ws.sealICloudHeaders(recoveryCode: code)
            defaults.set(sealed.recovery, forKey: "icloudHeaderR:\(id)")
            errorMessage = nil
            await sync?.syncNow()
            return true
        } catch {
            errorMessage = Self.describe(error)
            return false
        }
    }

    /// Before a round: iCloud must hold this vault (or none yet), on the
    /// account this vault syncs with.
    private func checkICloudVault(_ ws: BregaWorkspace) async throws {
        guard let directory, let syncDatabase, let id = vaultId else { return }
        if isLocalOnly(id) { throw SyncPauseError(reason: .localOnly) }
        let account = Self.hash(try await syncDatabase.accountID())
        let key = "icloudAccount:\(id)"
        if let known = defaults.string(forKey: key), known != account {
            throw SyncPauseError(reason: .differentAccount)
        }
        guard let remote = try await directory.remoteVault() else { return }
        guard remote.vaultTag == (try await ws.vaultTag()) else {
            await setConflict(remote)
            throw SyncPauseError(reason: .otherVault)
        }
        defaults.set(account, forKey: key)
    }

    /// No feed in iCloud: make it hold this vault (FR-015, T040).
    private func claimICloud() async throws {
        guard let directory, let syncDatabase, let ws = workspace, let id = vaultId else {
            throw SyncTransportError.feedMissing
        }
        let tag = try await ws.vaultTag()
        let headerK = try await ws.sealICloudHeaderKey()
        switch try await directory.claim(tag: tag, headerR: pendingHeaderR(id), headerK: headerK) {
        case .claimed:
            defaults.set(Self.hash(try await syncDatabase.accountID()), forKey: "icloudAccount:\(id)")
        case .otherVault(let remote):
            await setConflict(remote)
            throw SyncPauseError(reason: .otherVault)
        }
    }

    /// After a round: upload a newly sealed `header-r`, or adopt a recovery
    /// code reset on another device (FR-012).
    private func maintainICloudHeaders(_ ws: BregaWorkspace) async {
        guard let directory, let id = vaultId,
              let remote = try? await directory.remoteVault()
        else { return }
        if let headerR = pendingHeaderR(id) {
            guard let headerK = try? await ws.sealICloudHeaderKey(),
                  (try? await directory.resealHeaders(headerR: headerR, headerK: headerK)) != nil
            else { return }
            defaults.removeObject(forKey: "icloudHeaderR:\(id)")
            if let fresh = try? await directory.remoteVault() {
                defaults.set(fresh.headerKTag, forKey: "icloudHeaderKTag:\(id)")
            }
            iCloudRecoveryReady = true
            return
        }
        iCloudRecoveryReady = remote.headerR != nil
        let seenKey = "icloudHeaderKTag:\(id)"
        guard let tag = remote.headerKTag, let headerK = remote.headerK,
              tag != defaults.string(forKey: seenKey)
        else { return }
        if (try? await ws.adoptHeader(headerK)) != nil {
            defaults.set(tag, forKey: seenKey)
        }
    }

    private func setConflict(_ remote: RemoteVault) async {
        vaultConflictNeedsCode = await syncedKey(opening: remote.headerK) == nil
        vaultConflict = remote
    }

    /// A change notification from iCloud (D2): sync now if unlocked.
    /// Ignored while locked; nothing syncs then (FR-016).
    func iCloudDidChange() {
        guard phase == .unlocked else { return }
        sync?.syncSoon()
    }

    private func isLocalOnly(_ id: String) -> Bool {
        defaults.bool(forKey: "icloudLocalOnly:\(id)")
    }

    /// D4: keep this device's vault, local and unsynced.
    func keepLocalVault() {
        guard let id = vaultId else { return }
        defaults.set(true, forKey: "icloudLocalOnly:\(id)")
        vaultConflict = nil
        sync?.pause(.localOnly)
    }

    /// D4: replace this device's vault with the one in iCloud. Call only
    /// after the owner saved a backup of this vault (``makeBackup()`` then
    /// ``backupSaved(_:saved:)`` with `saved: true`). Uses the synced key
    /// when this device has it, otherwise `code`.
    func useICloudVault(code: String?) async {
        guard let directory, let session = workspace, lastBackupDate != nil else {
            errorMessage = "Save a backup of this vault first."
            return
        }
        await run {
            guard let remote = try await directory.remoteVault() else { return }
            let joined: (ws: BregaWorkspace, key: Data, id: String)
            if let found = await syncedKey(opening: remote.headerK), let headerK = remote.headerK {
                try await presence.authenticate(reason: "Open your brega vault from iCloud")
                try? FileManager.default.removeItem(atPath: joiningPath)
                let ws = try await BregaWorkspace.join(
                    path: joiningPath, sealedHeaderK: headerK, vaultKey: found.key, deviceLabel: Self.deviceLabel
                )
                joined = (ws, found.key, found.id)
            } else if let code, let headerR = remote.headerR {
                try? FileManager.default.removeItem(atPath: joiningPath)
                let result = try await BregaWorkspace.join(
                    path: joiningPath, sealedHeaderR: headerR, recoveryCode: code, deviceLabel: Self.deviceLabel
                )
                joined = (result.workspace, result.vaultKey, try await BregaWorkspace.vaultInfo(path: joiningPath).vaultId)
            } else {
                throw remote.headerR == nil ? ICloudJoinError.recoveryNotSetUp : ICloudJoinError.noSyncedKey
            }
            // The iCloud vault opened; now retire this one (its backup is saved).
            sync?.stop()
            try await session.lock()
            workspace = nil
            client = LockedCoreClient()
            let aside = vaultPath + ".replaced"
            try? FileManager.default.removeItem(atPath: aside)
            try FileManager.default.moveItem(atPath: vaultPath, toPath: aside)
            do {
                try await finishJoin(joined.ws, key: joined.key, vaultId: joined.id)
            } catch {
                // Put this vault back and return to the lock screen.
                try? FileManager.default.moveItem(atPath: aside, toPath: vaultPath)
                phase = .locked
                refreshPhaseAfterLock()
                throw error
            }
            try? FileManager.default.removeItem(atPath: aside)
            vaultConflict = nil
        }
    }

    private static func hash(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Lock

    func lock() {
        guard !isBusy else { return }
        if let live = client as? BregaCoreClient {
            Task { try? await live.lock() }
        }
        sync?.stop()
        vaultConflict = nil
        client = LockedCoreClient()
        workspace = nil
        pendingWorkspace = nil
        pendingRecoveryCode = nil
        phase = .locked
        refreshPhaseAfterLock()
        selectedSidebarItem = .today
        selectedTaskId = nil
        selectedTaskIds = []
        // Scheduled alerts stay: a phase still ends while locked.
        activeFocus = nil
        focusDeadline?.cancel()
        didExplicitlyLock = true
        didAttemptAutoUnlock = false
    }

    private func refreshPhaseAfterLock() {
        guard let id = vaultId else {
            phase = vaultExists ? .recover : .welcome
            return
        }
        if !(keyStore.hasDeviceKey(vaultId: id) || keyStore.hasSyncedKey(vaultId: id)) {
            phase = .recover
        }
    }

    // MARK: - Internals

    /// Whether this device issued a recovery code the user hasn't confirmed
    /// for the current vault (set at creation and reset, cleared on
    /// confirmation). Other devices never see this flag, so they don't rotate
    /// a code saved elsewhere.
    private var recoveryPending: Bool {
        get { vaultId.map { defaults.bool(forKey: "recoveryCodePending:\($0)") } ?? false }
        set { if let id = vaultId { defaults.set(newValue, forKey: "recoveryCodePending:\(id)") } }
    }

    private func storeKey(_ key: Data, vaultId id: String) {
        do {
            try keyStore.save(key, vaultId: id)
            keyNotStoredReason = nil
        } catch {
            keyNotStoredReason = Self.describe(error)
        }
    }

    /// After opening: if this device issued a code the user never confirmed
    /// (e.g. the app quit on that screen), issue a new one and ask again.
    private func afterOpen(_ ws: BregaWorkspace) async {
        if !recoveryPending {
            await enter(ws)
            return
        }
        // Without a stored key, rotating would leave nothing that opens the
        // vault if the app quit before the new code was saved. The user just
        // used the code (or created the vault this session), so keep it.
        guard hasStoredKey else {
            recoveryPending = false
            await enter(ws)
            return
        }
        do {
            let code = try await ws.resetRecoveryCode()
            await sealForICloud(ws, code: code)
            pendingWorkspace = ws
            pendingRecoveryCode = code
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    private func enter(_ ws: BregaWorkspace) async {
        workspace = ws
        client = BregaCoreClient(workspace: ws)
        sync?.start(ws)
        if let id = vaultId, isLocalOnly(id) { sync?.pause(.localOnly) }
        phase = .unlocked
        errorMessage = nil
        didExplicitlyLock = false
        didAttemptAutoUnlock = false
        await becameActive()
    }

    private func run(_ body: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await body()
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    private static var deviceLabel: String {
        ProcessInfo.processInfo.hostName
    }

    static func describe(_ error: Error) -> String {
        if error is SyncDatabaseError || error is SyncTransportError || error is SyncPauseError {
            return SyncCoordinator.reason(for: error).message
        }
        if let e = error as? BregaError {
            switch e {
            case .InvalidCredentials:
                return "That recovery code doesn't open this vault."
            case .InvalidInput:
                return "Recovery codes have 26 letters and digits."
            case .VaultNotFound:
                return "No vault found on this device."
            default:
                return "Something went wrong opening the vault. Please try again."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
