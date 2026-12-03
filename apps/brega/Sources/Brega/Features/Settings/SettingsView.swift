import SwiftUI

/// Settings: vault, security, and about.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var confirmReset = false
    @State private var backup: (url: URL, file: BackupFile)?
    @State private var backingUp = false

    var body: some View {
        List {
            Section("Vault") {
                LabeledContent("Location", value: appState.client.vaultPath())
                    .font(.caption)
                    .textSelection(.enabled)
                Button("Lock Vault", role: .destructive) {
                    appState.lock()
                }
                .foregroundStyle(BregaTheme.Colors.destructive)
                .disabled(appState.isBusy)
            }

            Section {
                LabeledContent("Unlock with", value: appState.unlockMethodLabel)
                LabeledContent("Key in iCloud Keychain", value: appState.hasSyncedKey ? "Yes" : "No")
                Button("Reset Recovery Code…") {
                    confirmReset = true
                }
                .disabled(appState.isBusy || !appState.hasStoredKey)
                if !appState.hasStoredKey {
                    Text("This device doesn't store the vault key, so your recovery code is the only way in and can't be reset here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = appState.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            } header: {
                Text("Security")
            } footer: {
                Text("The vault key is kept in the Keychain. Your recovery code opens the vault on a device that doesn't have the key.")
            }
            .alert("Reset recovery code?", isPresented: $confirmReset) {
                Button("Reset", role: .destructive) {
                    Task { await appState.resetRecoveryCode() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your current recovery code will stop working. You'll be shown a new one to save.")
            }

            Section {
                Button {
                    makeBackup()
                } label: {
                    if backingUp {
                        ProgressView()
                    } else {
                        Label("Back Up Now…", systemImage: "externaldrive.badge.plus")
                    }
                }
                .disabled(backingUp || appState.isBusy)
                .accessibilityIdentifier("backUpNow")
                LabeledContent(
                    "Last backup",
                    value: appState.lastBackupDate?.formatted(date: .abbreviated, time: .shortened) ?? "Never on this device"
                )
            } header: {
                Text("Backup")
            } footer: {
                Text("Saves an encrypted copy of everything to a file you choose, like in Files or iCloud Drive. Restore it on any device with your recovery code. If you replace your recovery code later, keep the old one for older backups.")
            }
            .fileExporter(
                isPresented: Binding(get: { backup != nil }, set: { if !$0 { finishBackup(saved: false) } }),
                document: backup?.file,
                contentType: .bregaBackup,
                defaultFilename: AppState.backupFileName(for: Date())
            ) { result in
                finishBackup(saved: (try? result.get()) != nil)
            }

            Section("About") {
                LabeledContent("Version", value: Self.version)
                Link(destination: URL(string: "https://github.com/kafkade/brega")!) {
                    Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: URL(string: "https://github.com/kafkade/brega/blob/main/LICENSE-APACHE")!) {
                    Label("License (Apache-2.0)", systemImage: "doc.text")
                }
            }
        }
        .navigationTitle("Settings")
    }

    private func makeBackup() {
        backingUp = true
        Task {
            defer { backingUp = false }
            guard let url = await appState.makeBackup() else { return }
            do {
                backup = (url, try BackupFile(url: url))
            } catch {
                appState.backupSaved(url, saved: false)
            }
        }
    }

    private func finishBackup(saved: Bool) {
        guard let url = backup?.url else { return }
        backup = nil
        appState.backupSaved(url, saved: saved)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
