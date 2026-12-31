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
                        .foregroundStyle(BregaTheme.Colors.destructive)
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

            if let sync = appState.sync {
                SyncSettingsSection(sync: sync)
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
                Link(destination: URL(string: "https://github.com/kafkade/brega/blob/main/LICENSE")!) {
                    Label("License (AGPL-3.0)", systemImage: "doc.text")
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

/// Sync status (spec 001 FR-010) and iCloud recovery setup (research R13).
private struct SyncSettingsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var typeSize
    let sync: SyncCoordinator
    @State private var enteringCode = false
    @State private var code = ""

    var body: some View {
        Section {
            // Stacked at accessibility sizes, where a row leaves the text a
            // narrow column beside the icon.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: BregaTheme.Spacing.sm))
                : AnyLayout(HStackLayout(spacing: BregaTheme.Spacing.sm))
            layout {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
                Text(statusText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sync: \(statusText)")
            .accessibilityIdentifier("syncStatus")
            if appState.hasICloud, appState.iCloudRecoveryReady == false {
                Text("iCloud recovery isn't set up. A new device without your iCloud Keychain can't open this vault from iCloud until you enter your recovery code here or reset it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("iCloudRecoveryNotSetUp")
                if enteringCode {
                    TextField(typeSize.recoveryCodePlaceholder, text: $code)
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .platformTextInputAutocapitalizationCharacters()
                        .accessibilityLabel("Recovery code")
                        .accessibilityIdentifier("setUpRecoveryCode")
                    Button("Set Up iCloud Recovery") {
                        let typed = code
                        Task {
                            if await appState.setUpICloudRecovery(code: typed) {
                                code = ""
                                enteringCode = false
                            }
                        }
                    }
                    .disabled(RecoveryCodeConfirmation.normalize(code).count != 26 || appState.isBusy)
                } else {
                    Button("Enter Recovery Code…") { enteringCode = true }
                        .accessibilityIdentifier("enterRecoveryCode")
                }
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("Your devices sync through your private iCloud. Everything is encrypted before it leaves this device.")
        }
    }

    private var statusText: String {
        switch sync.status {
        case .syncing:
            "Syncing…"
        case .idle(let at?):
            "Last synced \(at.formatted(date: .abbreviated, time: .shortened))"
        case .idle(nil):
            "Not synced yet"
        case .paused(let reason):
            reason.message
        }
    }

    private var symbol: String {
        switch sync.status {
        case .syncing: "arrow.triangle.2.circlepath"
        case .idle: "checkmark.icloud"
        case .paused: "exclamationmark.icloud"
        }
    }
}
