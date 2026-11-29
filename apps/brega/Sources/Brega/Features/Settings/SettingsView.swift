import SwiftUI

/// Settings: vault, security, and about.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var confirmReset = false

    var body: some View {
        List {
            Section("Vault") {
                LabeledContent("Location", value: appState.client.vaultPath())
                    .font(.caption)
                    .textSelection(.enabled)
                Button("Lock Vault", role: .destructive) {
                    appState.lock()
                }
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

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
