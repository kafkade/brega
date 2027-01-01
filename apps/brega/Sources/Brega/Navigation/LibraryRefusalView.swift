import SwiftUI

/// A library, or an earlier build's vault, that can't be opened: what's
/// wrong, in plain words, and that nothing was changed (spec 003, User
/// Stories 2 and 3). Erasing this device's library comes with kafkade-core's
/// shared folder removal (spec 003, Phase 10); until then the owner can only
/// try again.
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
            Text("Your vault is on this device, but the key that opens it isn't. Your library and its key are kept.")
                .font(.callout)
                .multilineTextAlignment(.center)
            Text("Your recovery code doesn't open this device's copy. It opens your vault from iCloud or from a backup.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TryAgainButton()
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
