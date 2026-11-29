import SwiftUI

/// brega — tasks, focus, time, and habits on iPhone and Mac.
///
/// The app entry point. Each `WindowGroup` window gets its own `AppState`.
/// Gates on vault status: locked → `VaultSetupView`, unlocked → `ContentView`.
@main
struct BregaApp: App {

    var body: some Scene {
        WindowGroup {
            RootSceneView()
        }
        .commands {
            BregaCommands()
        }
    }
}

/// Per-window root view that owns its own `AppState`, so sidebar selection
/// and task state don't bleed across windows. Handles `brega://` URLs.
private struct RootSceneView: View {
    @State private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch appState.vaultStatus {
            case .locked, .unlocking, .error:
                VaultSetupView()
            case .unlocked:
                ContentView()
            }
        }
        .environment(appState)
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background || phase == .inactive else { return }
            guard case .unlocked = appState.vaultStatus else { return }
            if appState.hasSyncConfiguration {
                Task { await appState.syncNow() }
            }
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
