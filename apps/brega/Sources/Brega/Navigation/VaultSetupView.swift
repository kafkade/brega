import SwiftUI

/// Lifecycle screens shown while the vault is not unlocked: welcome (create
/// or recover), unlock with Face ID / Touch ID, and recover with a code.
struct VaultSetupView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            // Scrolls so nothing is cut off at large text sizes; at least as
            // tall as the screen, so the spacers still center the content.
            GeometryReader { proxy in
                ScrollView {
                    content
                        .frame(minHeight: proxy.size.height)
                }
            }
            .platformHiddenNavigationBar()
        }
    }

    private var content: some View {
        VStack(spacing: BregaTheme.Spacing.xxl) {
            Spacer()
            header
            Spacer()
            Group {
                switch appState.phase {
                case .welcome:
                    WelcomeActions()
                case .locked:
                    UnlockActions()
                case .recover, .unlocked:
                    RecoverForm(intro: "Enter the recovery code you saved when you created the vault.")
                }
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, BregaTheme.Spacing.xxl)
            if let message = appState.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BregaTheme.Colors.destructive)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, BregaTheme.Spacing.xxl)
                    .accessibilityIdentifier("vaultError")
            }
            Spacer()
        }
    }

    private var header: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 72))
                .foregroundStyle(BregaTheme.Colors.accent)
                .accessibilityHidden(true)
            Text("brega")
                .font(.largeTitle)
                .bold()
            Text("Tasks, focus, time, and habits — private and encrypted.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, BregaTheme.Spacing.xxl)
    }
}

/// First launch: open the vault from iCloud when there is one; otherwise
/// create a vault, recover one, or restore a backup. Never creates a second
/// vault silently while iCloud may hold one (spec 001 FR-002).
private struct WelcomeActions: View {
    @Environment(AppState.self) private var appState
    @State private var showRecover = false
    @State private var picking = false
    @State private var candidate: AppState.BackupCandidate?
    @State private var confirmCreate = false

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            if let candidate {
                RestoreBackupForm(candidate: candidate)
                SecondaryAction("Back") { self.candidate = nil }
            } else if showRecover {
                if case .found = appState.iCloudCheck {
                    ICloudRecoverForm()
                } else {
                    RecoverForm(intro: "Enter the recovery code of the vault you want to open.")
                }
                SecondaryAction("Back") { showRecover = false }
            } else {
                switch appState.iCloudCheck {
                case .checking:
                    ProgressView("Looking for your vault in iCloud…")
                        .accessibilityIdentifier("checkingICloud")
                case .found(_, let joinable):
                    ICloudVaultOffer(canUseSyncedKey: joinable != nil, showRecover: $showRecover)
                case .failed(let reason):
                    ICloudUnavailable(reason: reason, confirmCreate: $confirmCreate)
                case .empty, .unavailable:
                    createButton
                    Text("No account or password. Your data stays encrypted on your devices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    SecondaryAction("I have a recovery code") { showRecover = true }
                        .accessibilityIdentifier("showRecover")
                }
                SecondaryAction("Restore from a backup") { picking = true }
                    .accessibilityIdentifier("restoreBackup")
            }
        }
        .task { await appState.checkICloud() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.bregaBackup, .data]) { result in
            guard case .success(let url) = result else { return }
            Task { candidate = await appState.inspectBackup(at: url) }
        }
        .alert("Create a new vault?", isPresented: $confirmCreate) {
            Button("Create New Vault", role: .destructive) {
                Task { await appState.createVault(confirmed: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("brega couldn't check iCloud. If you already have a vault on another device, a new one won't contain its data.")
        }
    }

    private var createButton: some View {
        Button {
            Task { await appState.createVault() }
        } label: {
            BusyLabel(title: "Create vault", busy: appState.isBusy)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(appState.isBusy || appState.iCloudCheck == .checking)
        .accessibilityIdentifier("createVault")
    }
}

/// iCloud holds a vault: open it with the key from iCloud Keychain, or
/// recover it with the code (Stories 1 and 3).
private struct ICloudVaultOffer: View {
    @Environment(AppState.self) private var appState
    let canUseSyncedKey: Bool
    @Binding var showRecover: Bool

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Label("Your vault is in iCloud", systemImage: "icloud")
                .font(.headline)
                .accessibilityIdentifier("iCloudVaultFound")
            if canUseSyncedKey {
                Button {
                    Task { await appState.joinICloudVault() }
                } label: {
                    BusyLabel(title: "Open Your iCloud Vault", busy: appState.isBusy)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(appState.isBusy)
                .accessibilityIdentifier("joinICloudVault")
                Text("Uses the key from your iCloud Keychain. Everything from your other devices downloads to this one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                SecondaryAction("Recover with your code instead") { showRecover = true }
                    .accessibilityIdentifier("showICloudRecover")
            } else {
                Text("This device doesn't have the vault key from iCloud Keychain. Enter your recovery code to open it.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button {
                    showRecover = true
                } label: {
                    Text("Recover with Your Code").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("showICloudRecover")
            }
        }
    }
}

/// iCloud couldn't be checked (offline, signed out): retry, or create a
/// vault only after confirming.
private struct ICloudUnavailable: View {
    @Environment(AppState.self) private var appState
    let reason: String
    @Binding var confirmCreate: Bool

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Label("Couldn't check iCloud for your vault", systemImage: "icloud.slash")
                .font(.headline)
                .accessibilityIdentifier("iCloudCheckFailed")
            Text(reason)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await appState.checkICloud() }
            } label: {
                Text("Try Again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("retryICloud")
            SecondaryAction("Create a New Vault…") { confirmCreate = true }
                .disabled(appState.isBusy)
                .accessibilityIdentifier("createVaultAnyway")
        }
    }
}

/// Recover the vault in iCloud with its recovery code.
private struct ICloudRecoverForm: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var code = ""

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Text("Enter the recovery code you saved when you created the vault.")
                .font(.callout)
                .multilineTextAlignment(.center)
            TextField(typeSize.recoveryCodePlaceholder, text: $code)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .platformTextInputAutocapitalizationCharacters()
                .accessibilityLabel("Recovery code")
                .accessibilityIdentifier("iCloudRecoveryCodeInput")
                .onSubmit(submit)
            Button(action: submit) {
                BusyLabel(title: "Recover from iCloud", busy: appState.isBusy)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(RecoveryCodeConfirmation.normalize(code).count != 26 || appState.isBusy)
            .accessibilityIdentifier("recoverFromICloud")
        }
    }

    private func submit() {
        guard RecoveryCodeConfirmation.normalize(code).count == 26 else { return }
        let typed = code
        Task {
            await appState.recoverFromICloud(code: typed)
            code = ""
        }
    }
}

/// Restore a picked backup: with this device's iCloud Keychain key when it
/// has that vault's, or with the backup's recovery code.
private struct RestoreBackupForm: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var typeSize
    let candidate: AppState.BackupCandidate
    @State private var code = ""

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Text(title)
                .font(.callout)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("backupPicked")
            if candidate.hasSyncedKey {
                Button {
                    Task { await appState.restoreBackup(candidate, code: nil) }
                } label: {
                    BusyLabel(title: "Restore", busy: appState.isBusy)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(appState.isBusy)
                .accessibilityIdentifier("restoreWithKey")
                Text("Uses the vault key from your iCloud Keychain. Or enter the recovery code:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("Enter the recovery code you had when this backup was made.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            TextField(typeSize.recoveryCodePlaceholder, text: $code)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .platformTextInputAutocapitalizationCharacters()
                .accessibilityIdentifier("restoreCodeInput")
                .onSubmit(submit)
            Button(action: submit) {
                BusyLabel(title: "Restore with code", busy: appState.isBusy && !code.isEmpty)
            }
            .buttonStyle(.bordered)
            .disabled(RecoveryCodeConfirmation.normalize(code).count != 26 || appState.isBusy)
            .accessibilityIdentifier("restoreWithCode")
        }
    }

    private var title: String {
        guard let date = candidate.createdAt else { return "Restore this backup?" }
        return "Backup from \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func submit() {
        guard RecoveryCodeConfirmation.normalize(code).count == 26 else { return }
        let typed = code
        Task {
            await appState.restoreBackup(candidate, code: typed)
            code = ""
        }
    }
}

/// Vault and key present: unlock with biometrics (prompted automatically
/// once per lock screen unless the user locked manually).
private struct UnlockActions: View {
    @Environment(AppState.self) private var appState
    @State private var showRecover = false

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            if showRecover {
                RecoverForm(intro: "Enter your recovery code.")
                SecondaryAction("Back") { showRecover = false }
            } else {
                let type = appState.biometricType
                Button {
                    Task { await appState.unlock() }
                } label: {
                    if appState.isBusy {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label(
                            type == .none ? "Unlock" : "Unlock with \(type.label)",
                            systemImage: type.systemImage
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(appState.isBusy)
                .accessibilityIdentifier("unlock")
                SecondaryAction("Use recovery code") { showRecover = true }
            }
        }
        .task {
            guard !appState.didExplicitlyLock, !appState.didAttemptAutoUnlock else { return }
            appState.didAttemptAutoUnlock = true
            try? await Task.sleep(for: .milliseconds(300))
            await appState.unlock()
        }
    }
}

/// Recovery code entry.
struct RecoverForm: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var typeSize
    let intro: String
    @State private var code = ""

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Text(intro)
                .font(.callout)
                .multilineTextAlignment(.center)
            TextField(typeSize.recoveryCodePlaceholder, text: $code)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .platformTextInputAutocapitalizationCharacters()
                .accessibilityIdentifier("recoveryCodeInput")
                .onSubmit(submit)
            Button(action: submit) {
                BusyLabel(title: "Open vault", busy: appState.isBusy)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(RecoveryCodeConfirmation.normalize(code).count != 26 || appState.isBusy)
            .accessibilityIdentifier("recover")
        }
    }

    private func submit() {
        guard RecoveryCodeConfirmation.normalize(code).count == 26 else { return }
        let typed = code
        Task {
            await appState.recover(code: typed)
            code = ""
        }
    }
}

/// A full-width button label that turns into a spinner while busy.
struct BusyLabel: View {
    let title: String
    let busy: Bool

    var body: some View {
        if busy {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            Text(title).frame(maxWidth: .infinity)
        }
    }
}

/// A text button for a secondary action, with the 44 pt minimum hit area on
/// iPhone (N-08).
struct SecondaryAction: View {
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .multilineTextAlignment(.center)
                .frame(minHeight: Self.minimumHeight)
                .contentShape(Rectangle())
        }
        .font(.callout)
    }

    #if os(iOS)
    private static let minimumHeight: CGFloat = 44
    #else
    private static let minimumHeight: CGFloat = 0
    #endif
}

extension DynamicTypeSize {
    /// A recovery code field's placeholder: the code's shape, or just its
    /// name at accessibility sizes, where the 30-character shape doesn't fit.
    var recoveryCodePlaceholder: String {
        isAccessibilitySize ? "Recovery code" : "XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX"
    }
}
