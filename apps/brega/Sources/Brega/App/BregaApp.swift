import SwiftUI
import UserNotifications

/// brega — tasks, focus, time, and habits on iPhone and Mac.
///
/// The app entry point. Gates on the vault lifecycle: recovery code to
/// confirm → `RecoveryCodeView`, unlocked → `ContentView`, otherwise
/// `VaultSetupView`.
@main
struct BregaApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(BregaAppDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(BregaAppDelegate.self) private var appDelegate
    #endif

    init() {
        // Focus alerts show as banners while the app is in front too.
        UNUserNotificationCenter.current().delegate = FocusAlertPresenter.shared
    }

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
        .tint(BregaTheme.Colors.accent)
        .sheet(isPresented: Binding(
            get: { appState.phase == .unlocked && appState.vaultConflict != nil },
            set: { _ in }
        )) {
            VaultConflictView().environment(appState)
        }
        // Another device changed the vault in iCloud (D2).
        .onReceive(NotificationCenter.default.publisher(for: .bregaICloudChanged)) { _ in
            appState.iCloudDidChange()
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        // A new local day or time zone: habits' "today" and streaks change.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await appState.becameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            Task { await appState.becameActive() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Pick up keys or vaults that changed while in the background.
            guard phase == .active else { return }
            appState.refreshPhase()
            Task { await appState.becameActive() }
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
        case "logbook":
            appState.selectedSidebarItem = .logbook
        case "habits":
            appState.selectedSidebarItem = .habits
        case "review":
            appState.selectedSidebarItem = .review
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

extension Notification.Name {
    /// A silent push from the vault's iCloud zone (spec 001 D2).
    static let bregaICloudChanged = Notification.Name("bregaICloudChanged")
}

/// Receives silent pushes from the vault's iCloud zone and passes them on;
/// each window's `AppState` syncs if it is unlocked. Registration for remote
/// notifications happens only in iCloud builds (`BREGA_ICLOUD`).
#if os(macOS)
final class BregaAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        NotificationCenter.default.post(name: .bregaICloudChanged, object: nil)
    }
}
#else
final class BregaAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .bregaICloudChanged, object: nil)
        }
        // Nothing syncs in the background; the app syncs if it is open.
        return .noData
    }
}
#endif
