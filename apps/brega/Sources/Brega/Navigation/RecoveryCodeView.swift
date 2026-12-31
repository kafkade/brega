import SwiftUI

/// Shows a new recovery code once and requires the user to confirm they
/// saved it by typing its last group (R-01).
struct RecoveryCodeView: View {
    @Environment(AppState.self) private var appState
    let code: String
    @State private var typed = ""
    @State private var mismatch = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BregaTheme.Spacing.lg) {
                Label("Save your recovery code", systemImage: "key.fill")
                    .font(.title2.bold())

                Text("This is the only way to open your vault on a new device or if this device loses its key. It is shown once and brega can't recover it for you.")
                    .fixedSize(horizontal: false, vertical: true)

                Text(code)
                    .font(.title3.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("recoveryCode")
                    .accessibilityLabel("Recovery code")
                    .accessibilityValue(code.map(String.init).joined(separator: " "))

                Text("Write it down or store it in your password manager.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if let reason = appState.keyNotStoredReason {
                    Label(
                        "The vault key couldn't be stored on this device (\(reason)) You'll need this code to open the vault next time.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(BregaTheme.Colors.warning)
                    .font(.callout)
                }

                Divider()

                Text("To confirm you saved it, type the last group (6 characters).")
                    .font(.callout)
                TextField(RecoveryCodeConfirmation.placeholder, text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .platformTextInputAutocapitalizationCharacters()
                    .accessibilityIdentifier("recoveryConfirmInput")
                    .onChange(of: typed) { mismatch = false }
                    .onSubmit(confirm)
                if mismatch {
                    Text("That doesn't match the last group of your code.")
                        .font(.caption)
                        .foregroundStyle(BregaTheme.Colors.destructive)
                }

                Button(action: confirm) {
                    Text("I've saved my recovery code").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("confirmRecoveryCode")
            }
            .frame(maxWidth: 520)
            .padding(BregaTheme.Spacing.xxl)
            .frame(maxWidth: .infinity)
        }
    }

    private func confirm() {
        let value = typed
        Task {
            if await appState.confirmRecoveryCode(typed: value) {
                typed = ""
            } else {
                mismatch = true
            }
        }
    }
}
