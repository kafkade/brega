import SwiftUI

/// A library, or an earlier build's vault, that can't be opened: what's
/// wrong, in plain words, and that nothing was changed (spec 003, User
/// Stories 2 and 3). The owner can try again, or erase this device's copy
/// after confirming.
struct LibraryRefusalView: View {
    @Environment(AppState.self) private var appState
    let reason: LibraryRefusal

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            ScreenHeadline("Your vault can't be opened", systemImage: "lock.trianglebadge.exclamationmark")
            Text(reason.message)
                .font(.callout)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("refusalReason")
            if let note = reason.keptNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            TryAgainButton()
            if reason != .busy {
                EraseButton(title: reason == .earlierBuild ? "Erase This Vault…" : "Erase This Device's Library…")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryRefused")
    }
}

/// A library whose key isn't on this device, as after moving to a new device
/// from a device backup that couldn't carry the key. Nothing changes.
struct WaitingForKeyView: View {
    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            ScreenHeadline("Waiting for this device's key", systemImage: "key")
            Text("Your vault is on this device, but the key that opens it isn't. Your library is kept.")
                .font(.callout)
                .multilineTextAlignment(.center)
            Text("Your recovery code doesn't open this device's copy. It opens your vault from iCloud or from a backup, once you erase this device's library.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TryAgainButton()
            EraseButton(title: "Erase This Device's Library…")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("waitingForKey")
    }
}

/// A build without a signing team can't keep a key in the Keychain, so it
/// can't keep a library (research R7).
struct KeysUnavailableView: View {
    var body: some View {
        VStack(spacing: BregaTheme.Spacing.md) {
            ScreenHeadline("This build can't keep your vault's key", systemImage: "key.slash")
            Text("brega keeps the key that opens your vault in this device's Keychain, which needs a build signed with a development team. Build it with BREGA_DEVELOPMENT_TEAM set (a free Personal Team works).")
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keysUnavailable")
    }
}

/// Erase this device's copy, after a confirmation that says what goes and
/// what stays (FR-007).
private struct EraseButton: View {
    @Environment(AppState.self) private var appState
    let title: LocalizedStringKey
    @State private var confirming = false

    var body: some View {
        SecondaryAction(title) { confirming = true }
            .foregroundStyle(BregaTheme.Colors.destructive)
            .disabled(appState.isBusy)
            .accessibilityIdentifier("eraseLibrary")
            .alert("Erase this device's copy?", isPresented: $confirming) {
                Button("Erase", role: .destructive) {
                    Task { await appState.eraseLibrary() }
                }
                .accessibilityIdentifier("confirmErase")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes your vault and its key from this device only. Your vault in iCloud, on your other devices, and in your backups isn't touched. Then you can open it from iCloud or restore a backup.")
            }
    }
}

private struct TryAgainButton: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Button {
            appState.tryAgain()
        } label: {
            Text("Try Again").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(appState.isBusy)
        .accessibilityIdentifier("tryAgain")
    }
}

/// A screen's headline with its icon above, so it wraps at every text size
/// instead of clipping beside the icon.
private struct ScreenHeadline: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        VStack(spacing: BregaTheme.Spacing.sm) {
            Image(systemName: systemImage)
                .font(.title2)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }
}
