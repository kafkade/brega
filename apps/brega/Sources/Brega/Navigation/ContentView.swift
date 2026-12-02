import SwiftUI

/// Root view once the vault is unlocked.
///
/// **Mac:** three-column `NavigationSplitView` (sidebar, list, task detail).
/// **iPhone:** a tab bar with Today, Inbox, Lists, Habits, and Timer.
struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState

        layout
            .accessibilityIdentifier("mainContent")
            .sheet(item: $appState.taskEditor) { TaskEditorView(request: $0) }
            .alert(
                "Couldn't complete that",
                isPresented: Binding(get: { appState.actionError != nil }, set: { if !$0 { appState.actionError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.actionError ?? "")
            }
            .onChange(of: appState.selectedSidebarItem) { _, newValue in
                if newValue.taskFilter == nil { appState.selectedTaskId = nil }
            }
            // Published for keyboard shortcut routing.
            .focusedSceneValue(\.sidebarItem, $appState.selectedSidebarItem)
            .focusedSceneValue(\.selectedTask, $appState.selectedTaskId)
            .focusedSceneValue(\.quickAddAction, quickAddCommand)
            .focusedSceneValue(\.completeTaskAction, completeTaskAction)
            .focusedSceneValue(\.toggleTimerAction, toggleTimerAction)
            .focusedSceneValue(\.startFocusAction, startFocusAction)
    }

    @ViewBuilder
    private var layout: some View {
        #if os(macOS)
        MacLayout(onNewTask: newTask)
        #else
        PhoneLayout(onNewTask: newTask)
        #endif
    }

    /// ⌘N from the menu on the Mac. On iPhone the visible screen's + button
    /// owns ⌘N, since it knows which list (or area) is showing.
    private var quickAddCommand: (() -> Void)? {
        #if os(macOS)
        newTask
        #else
        nil
        #endif
    }

    private var newTask: () -> Void {
        { appState.newTask(in: appState.selectedSidebarItem.taskFilter) }
    }

    private var completeTaskAction: (() -> Void)? {
        guard let taskId = appState.selectedTaskId else { return nil }
        return {
            Task {
                try? await appState.client.completeTask(id: taskId)
                appState.dataDidChange()
            }
        }
    }

    /// Stop the selected task's timer, or start one on it (stopping any other).
    private var toggleTimerAction: (() -> Void)? {
        guard let taskId = appState.selectedTaskId else { return nil }
        return {
            Task {
                do {
                    if try await appState.client.currentTimer()?.taskId == taskId {
                        _ = try await appState.client.stopTimer()
                    } else if let task = try await appState.client.getTask(id: taskId) {
                        _ = try await appState.client.startTimer(title: task.title, taskId: taskId)
                    }
                    appState.dataDidChange()
                } catch {
                    appState.actionError = error.localizedDescription
                }
            }
        }
    }

    /// Focus on the selected task (or on nothing in particular).
    private var startFocusAction: () -> Void {
        {
            Task {
                do {
                    try await appState.startFocus(taskId: appState.selectedTaskId)
                } catch {
                    appState.actionError = error.localizedDescription
                }
            }
        }
    }
}

/// The "+" toolbar button that opens the task editor.
private struct NewTaskButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("New Task", systemImage: "plus")
        }
        .help("New Task (⌘N)")
        #if !os(macOS)
        .keyboardShortcut("n", modifiers: .command)
        #endif
        .accessibilityIdentifier("newTask")
    }
}

#if os(macOS)
// MARK: - Mac

private struct MacLayout: View {
    @Environment(AppState.self) private var appState
    let onNewTask: () -> Void

    var body: some View {
        @Bindable var appState = appState

        NavigationSplitView {
            SidebarView(selection: $appState.selectedSidebarItem)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } content: {
            contentColumn
                .navigationSplitViewColumnWidth(min: 280, ideal: 360)
                .toolbar {
                    if appState.selectedSidebarItem.taskFilter != nil {
                        ToolbarItem(placement: .primaryAction) { NewTaskButton(action: onNewTask) }
                    }
                }
        } detail: {
            detailColumn
        }
    }

    @ViewBuilder
    private var contentColumn: some View {
        @Bindable var appState = appState

        switch appState.selectedSidebarItem {
        case .habits: HabitsView()
        case .timer: TimerView()
        case .review: WeeklyReviewView()
        case .settings: SettingsView()
        default:
            if let filter = appState.selectedSidebarItem.taskFilter {
                TaskListView(filter: filter, selectedTaskId: $appState.selectedTaskId)
                    .id(filter)
            }
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let taskId = appState.selectedTaskId {
            TaskDetailView(taskId: taskId) { appState.selectedTaskId = nil }
                .id(taskId)
        } else {
            ContentUnavailableView(
                "No Task Selected",
                systemImage: "sidebar.right",
                description: Text("Select a task to see its details.")
            )
        }
    }
}

#else
// MARK: - iPhone

private struct PhoneLayout: View {
    @Environment(AppState.self) private var appState
    let onNewTask: () -> Void

    @State private var tab: PhoneTab = .today

    var body: some View {
        TabView(selection: $tab) {
            ForEach(PhoneTab.allCases, id: \.self) { tab in
                NavigationStack {
                    root(for: tab)
                        .navigationDestination(for: String.self) { TaskDetailView(taskId: $0) }
                        .navigationDestination(for: SidebarItem.self) { item in
                            if item == .review {
                                WeeklyReviewView()
                            } else if let filter = item.taskFilter {
                                TaskListView(filter: filter, selectedTaskId: .constant(nil))
                                    .toolbar { newTaskToolbar(filter) }
                            }
                        }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                NavigationLink {
                                    SettingsView()
                                } label: {
                                    Label("Settings", systemImage: "gear")
                                }
                            }
                        }
                }
                .tabItem { Label(tab.title, systemImage: tab.icon) }
                .tag(tab)
            }
        }
        .onChange(of: tab) { _, newValue in
            if let item = newValue.sidebarItem { appState.selectedSidebarItem = item }
        }
        .onChange(of: appState.selectedSidebarItem) { _, item in
            // Deep links and shortcuts choose a list; follow it when it has a tab.
            if let match = PhoneTab.allCases.first(where: { $0.sidebarItem == item }) { tab = match }
        }
    }

    @ViewBuilder
    private func root(for tab: PhoneTab) -> some View {
        switch tab {
        case .today:
            TaskListView(filter: .today, selectedTaskId: .constant(nil))
                .toolbar { newTaskToolbar(.today) }
        case .inbox:
            TaskListView(filter: .inbox, selectedTaskId: .constant(nil))
                .toolbar { newTaskToolbar(.inbox) }
        case .lists:
            AreasView()
        case .habits:
            HabitsView()
        case .timer:
            TimerView()
        }
    }

    @ToolbarContentBuilder
    private func newTaskToolbar(_ filter: TaskFilter) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            NewTaskButton { appState.newTask(in: filter) }
        }
    }
}

private enum PhoneTab: CaseIterable {
    case today, inbox, lists, habits, timer

    var title: String {
        switch self {
        case .today: "Today"
        case .inbox: "Inbox"
        case .lists: "Lists"
        case .habits: "Habits"
        case .timer: "Timer"
        }
    }

    var icon: String {
        switch self {
        case .today: "sun.max.fill"
        case .inbox: "tray.fill"
        case .lists: "square.stack"
        case .habits: "flame.fill"
        case .timer: "timer"
        }
    }

    var sidebarItem: SidebarItem? {
        switch self {
        case .today: .today
        case .inbox: .inbox
        case .habits: .habits
        case .timer: .timer
        case .lists: nil
        }
    }
}
#endif
