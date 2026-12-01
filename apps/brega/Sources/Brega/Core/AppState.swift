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

    /// Record that tasks or areas changed.
    func dataDidChange() { dataVersion &+= 1 }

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
        defaults: UserDefaults = .standard
    ) {
        self.vaultPath = vaultPath
        self.keyStore = keyStore
        self.presence = presence
        self.defaults = defaults
        refreshPhase()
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
            defaults: UserDefaults(suiteName: "brega-ui-\(UUID().uuidString)") ?? .standard
        )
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

    /// Create a new vault, store its key, and show the recovery code.
    func createVault() async {
        await run {
            let created = try await BregaWorkspace.createVault(
                path: vaultPath, deviceLabel: Self.deviceLabel
            )
            let id = try await BregaWorkspace.vaultInfo(path: vaultPath).vaultId
            vaultId = id
            storeKey(created.vaultKey, vaultId: id)
            recoveryPending = true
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

    // MARK: - Lock

    func lock() {
        guard !isBusy else { return }
        if let live = client as? BregaCoreClient {
            Task { try? await live.lock() }
        }
        client = LockedCoreClient()
        workspace = nil
        pendingWorkspace = nil
        pendingRecoveryCode = nil
        phase = .locked
        refreshPhaseAfterLock()
        selectedSidebarItem = .today
        selectedTaskId = nil
        selectedTaskIds = []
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
            pendingWorkspace = ws
            pendingRecoveryCode = code
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    private func enter(_ ws: BregaWorkspace) async {
        workspace = ws
        client = BregaCoreClient(workspace: ws)
        phase = .unlocked
        errorMessage = nil
        didExplicitlyLock = false
        didAttemptAutoUnlock = false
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
