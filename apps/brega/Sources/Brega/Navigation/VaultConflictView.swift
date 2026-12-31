import SwiftUI

/// iCloud holds a different vault than this device's (spec 001 D4). The
/// owner keeps this vault local and unsynced, or replaces it with the
/// iCloud vault after saving a backup of it. Never merged or replaced
/// silently.
struct VaultConflictView: View {
    @Environment(AppState.self) private var appState
    @State private var backup: (url: URL, file: BackupFile)?
    @State private var backupSaved = false
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your iCloud account already has a brega vault, and it isn't the one on this device. They won't be merged.")
                } header: {
                    Label("A different vault is in iCloud", systemImage: "exclamationmark.icloud")
                }

                Section {
                    if backupSaved {
                        Label("Backup saved", systemImage: "checkmark.circle")
                            .accessibilityIdentifier("conflictBackupSaved")
                        if appState.vaultConflictNeedsCode {
                            TextField("Recovery code of the iCloud vault", text: $code)
                                .font(.body.monospaced())
                                .autocorrectionDisabled()
                                .platformTextInputAutocapitalizationCharacters()
                                .accessibilityIdentifier("conflictRecoveryCode")
                        }
                        Button("Replace with the iCloud Vault", role: .destructive) {
                            Task { await appState.useICloudVault(code: appState.vaultConflictNeedsCode ? code : nil) }
                        }
                        .disabled(appState.isBusy
                            || (appState.vaultConflictNeedsCode && RecoveryCodeConfirmation.normalize(code).count != 26))
                        .accessibilityIdentifier("useICloudVault")
                    } else {
                        Button("Back Up This Vault First…") { makeBackup() }
                            .disabled(appState.isBusy)
                            .accessibilityIdentifier("conflictBackUp")
                    }
                } header: {
                    Text("Use the iCloud vault")
                } footer: {
                    Text("Save an encrypted backup of this device's vault, then replace it with the one in iCloud. You can restore the backup later with this vault's recovery code.")
                }

                Section {
                    Button("Keep This Vault on This Device") { appState.keepLocalVault() }
                        .accessibilityIdentifier("keepLocalVault")
                } footer: {
                    Text("This vault stays here and doesn't sync.")
                }

                if let message = appState.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BregaTheme.Colors.destructive)
                        .accessibilityIdentifier("conflictError")
                }
            }
            .navigationTitle("iCloud Vault")
        }
        .interactiveDismissDisabled()
        .fileExporter(
            isPresented: Binding(get: { backup != nil }, set: { if !$0 { finish(saved: false) } }),
            document: backup?.file,
            contentType: .bregaBackup,
            defaultFilename: AppState.backupFileName(for: Date())
        ) { result in
            finish(saved: (try? result.get()) != nil)
        }
    }

    private func makeBackup() {
        Task {
            guard let url = await appState.makeBackup() else { return }
            do {
                backup = (url, try BackupFile(url: url))
            } catch {
                appState.backupSaved(url, saved: false)
            }
        }
    }

    private func finish(saved: Bool) {
        guard let url = backup?.url else { return }
        backup = nil
        appState.backupSaved(url, saved: saved)
        if saved { backupSaved = true }
    }
}
