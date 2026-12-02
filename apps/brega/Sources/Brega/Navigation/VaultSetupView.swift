import SwiftUI

/// Lifecycle screens shown while the vault is not unlocked: welcome (create
/// or recover), unlock with Face ID / Touch ID, and recover with a code.
struct VaultSetupView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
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
                        .foregroundStyle(.red)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, BregaTheme.Spacing.xxl)
                        .accessibilityIdentifier("vaultError")
                }
                Spacer()
            }
            .platformHiddenNavigationBar()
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

/// First launch: create a vault, recover one, or restore a backup.
private struct WelcomeActions: View {
    @Environment(AppState.self) private var appState
    @State private var showRecover = false
    @State private var picking = false
    @State private var candidate: AppState.BackupCandidate?

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            if let candidate {
                RestoreBackupForm(candidate: candidate)
                Button("Back") { self.candidate = nil }
                    .font(.callout)
            } else if showRecover {
                RecoverForm(intro: "Enter the recovery code of the vault you want to open.")
                Button("Back") { showRecover = false }
                    .font(.callout)
            } else {
                Button {
                    Task { await appState.createVault() }
                } label: {
                    BusyLabel(title: "Create vault", busy: appState.isBusy)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(appState.isBusy)
                .accessibilityIdentifier("createVault")
                Text("No account or password. Your data stays encrypted on your devices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("I have a recovery code") { showRecover = true }
                    .font(.callout)
                    .accessibilityIdentifier("showRecover")
                Button("Restore from a backup") { picking = true }
                    .font(.callout)
                    .accessibilityIdentifier("restoreBackup")
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.bregaBackup, .data]) { result in
            guard case .success(let url) = result else { return }
            Task { candidate = await appState.inspectBackup(at: url) }
        }
    }
}

/// Restore a picked backup: with this device's iCloud Keychain key when it
/// has that vault's, or with the backup's recovery code.
private struct RestoreBackupForm: View {
    @Environment(AppState.self) private var appState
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
            TextField("XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX", text: $code)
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
                Button("Back") { showRecover = false }
                    .font(.callout)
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
                Button("Use recovery code") { showRecover = true }
                    .font(.callout)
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
    let intro: String
    @State private var code = ""

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            Text(intro)
                .font(.callout)
                .multilineTextAlignment(.center)
            TextField("XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX", text: $code)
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
