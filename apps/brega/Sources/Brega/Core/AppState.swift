import CryptoKit
import SwiftUI
import BregaSwift

/// App-wide observable state: the library's lifecycle (onboarding, unlock,
/// refusals) and navigation.
///
/// Unlock model (spec 003, ADR-025): this device's library is kafkade-core's
/// shared store, keyed by a random key made on this device and kept only in
/// its Keychain behind Face ID, Touch ID or the passcode
/// (``LibraryKeyStore``). Opening never creates, resets or replaces a
/// library: one that can't be opened is explained and kept. The recovery
/// code, shown once at creation, opens the vault from iCloud or a backup,
/// never this device's library. There is no password. One instance per
/// scene; the Mac app has a single window so the lifecycle isn't duplicated.
@Observable
@MainActor
final class AppState {

    /// Which lifecycle screen to show.
    enum Phase: Equatable, Sendable {
        /// No library yet: create one, open the vault from iCloud, or restore
        /// a backup.
        case welcome
        /// A library and its key on this device.
        case locked
        /// A library whose key isn't on this device (yet): nothing changes.
        case waitingForKey
        /// A library, or an earlier build's vault, that can't be opened, and
        /// why. Kept as it is.
        case refused(LibraryRefusal)
        /// This build can't keep a key in the Keychain (no signing team).
        case keysUnavailable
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

    /// Where the library lives.
    let location: LibraryLocation
    /// The current library's id (from the pointer), which names its key.
    private(set) var libraryId: Data?
    /// The vault's id, once its library is open: it names the synced vault
    /// key and this device's per-vault settings.
    private(set) var vaultId: String?
    private let libraryKeys: LibraryKeyStore
    /// The synced iCloud Keychain copy of the vault key, for joining.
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

    /// Whether this device has its library's key, so the recovery code can
    /// be rotated.
    var hasStoredKey: Bool {
        guard let id = libraryId else { return false }
        return libraryKeys.exists(id) == .exists
    }

    // MARK: - Init

    init(
        location: LibraryLocation = LibraryLocation(),
        libraryKeys: LibraryKeyStore = .system(),
        keyStore: any VaultKeyStore = KeychainVaultKeyStore(),
        presence: any UserPresenceCheck = SystemUserPresenceCheck(),
        defaults: UserDefaults = .standard,
        alertCenter: any FocusAlertCenter = SystemFocusAlertCenter(),
        syncTransport: (any SyncTransport)? = nil,
        syncDatabase: (any SyncDatabase)? = nil,
        syncDebounce: Duration = .seconds(2)
    ) {
        self.location = location
        self.libraryKeys = libraryKeys
        self.keyStore = keyStore
        self.presence = presence
        self.defaults = defaults
        self.alertCenter = alertCenter
        self.syncDatabase = syncDatabase
        self.directory = syncDatabase.map { VaultDirectory(database: $0) }
        let transport = syncTransport ?? syncDatabase.map { CloudKitSyncTransport(database: $0) }
        self.syncTransport = transport
        self.sync = transport.map { SyncCoordinator(transport: $0, debounce: syncDebounce) }
        refreshPhase()
        sync?.onRemoteChanges = { [weak self] in await self?.remoteDataDidChange() }
        if directory != nil {
            sync?.beforeRound = { [weak self] ws in try await self?.checkICloudVault(ws) }
            sync?.onFeedMissing = { [weak self] in try await self?.claimICloud() }
            sync?.afterRound = { [weak self] ws in await self?.maintainICloudHeaders(ws) }
        }
    }

    /// Build the state for this launch. `-uiTesting` uses an in-memory
    /// Keychain and a fresh location; `-uiTestingRefusal <reason>` (debug
    /// builds) starts on that refusal.
    static func forLaunch() -> AppState {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-uiTesting") else {
            return AppState()
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brega-ui-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = AppState(
            location: LibraryLocation(root: dir),
            libraryKeys: .inMemory(),
            keyStore: InMemoryVaultKeyStore(),
            presence: FixedUserPresenceCheck(),
            defaults: UserDefaults(suiteName: "brega-ui-\(UUID().uuidString)") ?? .standard,
            alertCenter: SilentFocusAlertCenter(),
            syncDatabase: Self.uiTestingSyncDatabase()
        )
        #if DEBUG
        if let index = arguments.firstIndex(of: "-uiTestingRefusal"), index + 1 < arguments.count {
            if arguments[index + 1] == "waiting" {
                // A library here whose key isn't: the launch decision finds it.
                let id = Data(repeating: 0xa5, count: 16)
                let folder = state.location.folder(for: id)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: folder.appendingPathComponent("library.db").path, contents: Data())
                try? state.location.setCurrentLibrary(id)
                state.refreshPhase()
            } else {
                state.phase = .refused(LibraryRefusal(rawValue: arguments[index + 1]) ?? .damaged)
            }
        }
        #endif
        return state
    }

    /// `-uiTestingICloud`: an empty in-memory iCloud zone (debug builds).
    private static func uiTestingSyncDatabase() -> (any SyncDatabase)? {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-uiTestingICloud") ? InMemorySyncDatabase() : nil
        #else
        nil
        #endif
    }

    /// Recompute the lifecycle phase from what is on disk and in the
    /// Keychain. A refusal stays until the owner tries again.
    func refreshPhase() {
        guard phase != .unlocked, pendingRecoveryCode == nil, !isBusy else { return }
        if case .refused = phase { return }
        decideLaunch()
    }

    /// Look again after a refusal or while waiting for the key.
    func tryAgain() {
        guard !isBusy else { return }
        errorMessage = nil
        didAttemptAutoUnlock = false
        decideLaunch()
    }

    /// The launch decision (data-model.md, "App states"). Reads names and
    /// Keychain items only; never creates, changes or deletes anything but a
    /// pointer to a folder with no library in it (plan Revision 1).
    private func decideLaunch() {
        guard libraryKeys.canKeepKeys else {
            libraryId = nil
            phase = .keysUnavailable
            return
        }
        if FileManager.default.fileExists(atPath: location.earlierBuildPackage.path) {
            libraryId = nil
            phase = .refused(.earlierBuild)
            return
        }
        guard let id = location.currentLibrary() else {
            libraryId = nil
            phase = .welcome
            return
        }
        switch try? libraryStatus(folder: location.folder(for: id).path, oldPackage: nil) {
        case .absent?, .leftoversOnly?:
            // A device restored from a backup without its library (D2), or
            // files removed outside brega: no library here.
            location.clearCurrentLibrary()
            libraryId = nil
            phase = .welcome
            return
        default:
            break
        }
        libraryId = id
        // A Keychain that can't answer now (device locked) isn't a missing
        // key: unlocking reads it again.
        phase = libraryKeys.exists(id) == .missing ? .waitingForKey : .locked
    }

    // MARK: - Create

    /// Whether creating a vault needs confirmation: iCloud may already hold
    /// one (it does, or it couldn't be checked) (FR-002).
    var createNeedsConfirmation: Bool {
        guard directory != nil else { return false }
        return iCloudCheck != .empty
    }

    /// Create a new library with a key made for it on this device, and show
    /// the recovery code. With iCloud, refuses unless iCloud holds no vault
    /// or the owner confirmed.
    func createVault(confirmed: Bool = false) async {
        guard phase == .welcome else { return }
        guard confirmed || !createNeedsConfirmation else {
            errorMessage = "Check iCloud for your vault first, or confirm creating a new one."
            return
        }
        await run {
            let (id, key) = try await newLibraryKey()
            let folder = location.folder(for: id)
            let created = try await BregaWorkspace.createLibrary(
                folder: folder.path, key: key, deviceLabel: Self.deviceLabel
            )
            try await adopt(created.workspace, id: id, folder: folder, vaultKey: created.vaultKey)
            recoveryPending = true
            await sealForICloud(created.workspace, code: created.recoveryCode)
            pendingWorkspace = created.workspace
            pendingRecoveryCode = created.recoveryCode
        }
    }

    /// A new library id and its key, saved in the Keychain before anything
    /// is created, so a library never exists without its key.
    private func newLibraryKey() async throws -> (id: Data, key: Data) {
        let id = try await BregaWorkspace.newLibraryId()
        let key = try await BregaWorkspace.newLibraryKey()
        try libraryKeys.save(key, for: id)
        return (id, key)
    }

    /// A library just created, joined or restored becomes this device's:
    /// protected and out of device backups, pointed at (last), and its vault
    /// key kept in iCloud Keychain for joining.
    private func adopt(_ ws: BregaWorkspace, id: Data, folder: URL, vaultKey: Data) async throws {
        location.protect(folder)
        try location.setCurrentLibrary(id)
        libraryId = id
        let vault = try await ws.syncDeviceInfo().vaultId
        vaultId = vault
        keyStore.save(vaultKey, vaultId: vault)
        await forgetAbandonedLibraries(except: id)
    }

    /// After a library became this device's: delete the keys of libraries
    /// whose folder has none of a library's files (removed outside brega, or
    /// never made), and erase folders an interrupted creation left with only
    /// leftovers, with their keys (T055). A complete library that isn't
    /// current stays until the owner erases it.
    private func forgetAbandonedLibraries(except current: Data) async {
        for id in libraryKeys.libraries() ?? [] where id != current {
            let folder = location.folder(for: id).path
            switch try? libraryStatus(folder: folder, oldPackage: nil) {
            case .absent?:
                libraryKeys.delete(id)
            case .leftoversOnly?:
                if (try? await BregaWorkspace.eraseLibrary(folder: folder)) != nil {
                    libraryKeys.delete(id)
                }
            default:
                break
            }
        }
    }

    // MARK: - Erase (spec 003, FR-007)

    /// Whether the current screen offers to erase: a library waiting for its
    /// key or refused, or an earlier build's vault; never one that is only
    /// busy.
    var canErase: Bool {
        switch phase {
        case .waitingForKey: libraryId != nil
        case .refused(let reason): reason != .busy
        default: false
        }
    }

    /// Erase this device's library, or an earlier build's vault, after the
    /// owner confirmed: its files first, then the pointer, then this device's
    /// keys for it. Never iCloud, other devices, backups, or the synced vault
    /// key. Then the welcome screen, to open the vault from iCloud or restore
    /// a backup.
    func eraseLibrary() async {
        guard canErase, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            if phase == .refused(.earlierBuild) {
                try await BregaWorkspace.eraseEarlierBuild(path: location.earlierBuildPackage.path)
                keyStore.deleteEarlierBuildDeviceCopies()
            } else if let id = libraryId {
                try await BregaWorkspace.eraseLibrary(folder: location.folder(for: id).path)
                location.clearCurrentLibrary()
                libraryKeys.delete(id)
                for other in libraryKeys.libraries() ?? [] where
                    (try? libraryStatus(folder: location.folder(for: other).path, oldPackage: nil)) == .absent
                {
                    libraryKeys.delete(other)
                }
            }
            libraryId = nil
            vaultId = nil
            didAttemptAutoUnlock = false
            decideLaunch()
        } catch {
            errorMessage = Self.describe(error)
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

    /// Unlock with this device's key (Face ID, Touch ID or passcode prompt).
    /// Cancelling leaves the library locked; a library that can't be opened
    /// is refused and kept. Keys are never deleted here.
    func unlock() async {
        guard !isBusy else { return }
        guard let id = libraryId else {
            refreshPhase()
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        switch libraryKeys.read(id, prompt: "Unlock your brega vault") {
        case .found(let key):
            do {
                let ws = try await BregaWorkspace.openLibrary(folder: location.folder(for: id).path, key: key)
                vaultId = try await ws.syncDeviceInfo().vaultId
                await afterOpen(ws)
            } catch BregaError.Refused(let reason) {
                phase = .refused(LibraryRefusal(reason))
            } catch BregaError.VaultNotFound {
                decideLaunch()
            } catch {
                errorMessage = Self.describe(error)
            }
        case .missing, .noLongerUsable:
            phase = .waitingForKey
        case .cancelled:
            break
        case .notAvailableNow:
            errorMessage = "Unlock this device, then try again."
        case .authenticationFailed:
            errorMessage = "Authentication failed."
        case .failed(let status):
            errorMessage = "The Keychain couldn't read your vault's key (error \(status))."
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

    /// Restore `candidate` into a new library on this device, with the
    /// recovery code that was current when it was made, or (when `code` is
    /// `nil`) the key from iCloud Keychain after a device-owner check. Only
    /// when there is no library here yet.
    func restoreBackup(_ candidate: BackupCandidate, code: String?) async {
        guard phase == .welcome, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            var syncedKey: Data?
            if code == nil {
                try await presence.authenticate(reason: "Restore your brega vault")
                syncedKey = try keyStore.loadSyncedKey(vaultId: candidate.vaultId)
            }
            let (id, key) = try await newLibraryKey()
            let folder = location.folder(for: id)
            let restored: (workspace: BregaWorkspace, vaultKey: Data)
            if let code {
                restored = try await BregaWorkspace.restoreLibraryBackup(
                    from: candidate.url.path, folder: folder.path, key: key, recoveryCode: code
                )
            } else if let syncedKey {
                let ws = try await BregaWorkspace.restoreLibraryBackup(
                    from: candidate.url.path, folder: folder.path, key: key, vaultKey: syncedKey
                )
                restored = (ws, syncedKey)
            } else {
                return
            }
            try? FileManager.default.removeItem(at: candidate.url)
            try await adopt(restored.workspace, id: id, folder: folder, vaultKey: restored.vaultKey)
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
                : Self.describe(BregaError.InvalidState(message: message))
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
            let (id, key) = try await newLibraryKey()
            let folder = location.folder(for: id)
            let ws = try await BregaWorkspace.joinLibrary(
                folder: folder.path, key: key, sealedHeaderK: headerK, vaultKey: found.key,
                deviceLabel: Self.deviceLabel
            )
            try await finishJoin(ws, id: id, folder: folder, vaultKey: found.key)
        }
    }

    /// Recover the vault in iCloud with its recovery code (Story 3).
    func recoverFromICloud(code: String) async {
        guard case .found(let remote, _) = iCloudCheck else { return }
        await run {
            guard let headerR = remote.headerR else { throw ICloudJoinError.recoveryNotSetUp }
            let (id, key) = try await newLibraryKey()
            let folder = location.folder(for: id)
            let joined = try await BregaWorkspace.joinLibrary(
                folder: folder.path, key: key, sealedHeaderR: headerR, recoveryCode: code,
                deviceLabel: Self.deviceLabel
            )
            try await finishJoin(joined.workspace, id: id, folder: folder, vaultKey: joined.vaultKey)
        }
    }

    /// Pull the whole feed into the new library, then make it this device's
    /// and enter it. Until the pointer moves to it, it isn't this device's
    /// library, so an interrupted join leaves the previous state (FR-005);
    /// its folder waits for the erase (spec 003, Phase 10). `replacing`: the
    /// open library it takes over from, locked once the join is complete.
    private func finishJoin(
        _ staged: BregaWorkspace, id: Data, folder: URL, vaultKey: Data,
        replacing: BregaWorkspace? = nil
    ) async throws {
        do {
            try await pullEverything(into: staged)
        } catch {
            try? await staged.lock()
            throw error
        }
        if let replacing {
            sync?.stop()
            try? await replacing.lock()
            workspace = nil
            client = LockedCoreClient()
        }
        try await adopt(staged, id: id, folder: folder, vaultKey: vaultKey)
        if let syncDatabase, let id = vaultId, let account = try? await syncDatabase.accountID() {
            defaults.set(Self.hash(account), forKey: "icloudAccount:\(id)")
        }
        iCloudCheck = .unavailable
        await enter(staged)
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

    /// D4: replace this device's vault with the one in iCloud, as a new
    /// library. Call only after the owner saved a backup of this vault
    /// (``makeBackup()`` then ``backupSaved(_:saved:)`` with `saved: true`).
    /// Uses the synced key when this device has it, otherwise `code`. The
    /// library it replaces stays on disk until the erase (spec 003, Phase 10).
    func useICloudVault(code: String?) async {
        guard let directory, let session = workspace, lastBackupDate != nil else {
            errorMessage = "Save a backup of this vault first."
            return
        }
        await run {
            guard let remote = try await directory.remoteVault() else { return }
            if let found = await syncedKey(opening: remote.headerK), let headerK = remote.headerK {
                try await presence.authenticate(reason: "Open your brega vault from iCloud")
                let (id, key) = try await newLibraryKey()
                let folder = location.folder(for: id)
                let ws = try await BregaWorkspace.joinLibrary(
                    folder: folder.path, key: key, sealedHeaderK: headerK, vaultKey: found.key,
                    deviceLabel: Self.deviceLabel
                )
                try await finishJoin(ws, id: id, folder: folder, vaultKey: found.key, replacing: session)
            } else if let code, let headerR = remote.headerR {
                let (id, key) = try await newLibraryKey()
                let folder = location.folder(for: id)
                let joined = try await BregaWorkspace.joinLibrary(
                    folder: folder.path, key: key, sealedHeaderR: headerR, recoveryCode: code,
                    deviceLabel: Self.deviceLabel
                )
                try await finishJoin(
                    joined.workspace, id: id, folder: folder, vaultKey: joined.vaultKey, replacing: session
                )
            } else {
                throw remote.headerR == nil ? ICloudJoinError.recoveryNotSetUp : ICloudJoinError.noSyncedKey
            }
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
        // A library created but not yet entered (its code unconfirmed) is
        // open too: close it, so it lets go of its lease.
        if let pending = pendingWorkspace {
            Task { try? await pending.lock() }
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
        guard let id = libraryId else {
            decideLaunch()
            return
        }
        if libraryKeys.exists(id) == .missing {
            phase = .waitingForKey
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
            case .Refused(let reason):
                return LibraryRefusal(reason).message
            default:
                return "Something went wrong opening the vault. Please try again."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
