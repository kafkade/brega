import SwiftUI

/// brega — tasks, focus, time, and habits on iPhone and Mac.
///
/// The app entry point. Gates on the vault lifecycle: recovery code to
/// confirm → `RecoveryCodeView`, unlocked → `ContentView`, otherwise
/// `VaultSetupView`.
@main
struct BregaApp: App {

    var body: some Scene {
        // One window on the Mac: the vault lifecycle (unlock, recovery-code
        // issuance and confirmation) lives in a single `AppState`.
        #if os(macOS)
        Window("brega", id: "main") {
            RootSceneView()
        }
        .commands {
            BregaCommands()
        }
        #else
        WindowGroup {
            RootSceneView()
        }
        .commands {
            BregaCommands()
        }
        #endif
    }
}

/// Per-window root view that owns its own `AppState`, so sidebar selection
/// and task state don't bleed across windows. Handles `brega://` URLs.
private struct RootSceneView: View {
    @State private var appState = AppState.forLaunch()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let code = appState.pendingRecoveryCode {
                RecoveryCodeView(code: code)
            } else if appState.phase == .unlocked {
                ContentView()
            } else {
                VaultSetupView()
            }
        }
        .environment(appState)
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: scenePhase) { _, phase in
            // Pick up keys or vaults that changed while in the background.
            if phase == .active { appState.refreshPhase() }
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "brega" else { return }
        let host = url.host() ?? ""

        switch host {
        case "today":
            appState.selectedSidebarItem = .today
        case "inbox":
            appState.selectedSidebarItem = .inbox
        case "upcoming":
            appState.selectedSidebarItem = .upcoming
        case "anytime":
            appState.selectedSidebarItem = .anytime
        case "someday":
            appState.selectedSidebarItem = .someday
        case "logbook":
            appState.selectedSidebarItem = .logbook
        case "habits":
            appState.selectedSidebarItem = .habits
        case "timer":
            appState.selectedSidebarItem = .timer
        case "task":
            let taskId = url.pathComponents.dropFirst().first
            if let taskId {
                appState.selectedSidebarItem = .today
                appState.selectedTaskId = taskId
            }
        case "habit":
            appState.selectedSidebarItem = .habits
        default:
            break
        }
    }
}
