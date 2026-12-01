import SwiftUI

/// A task's details with edit, complete or reopen, and delete.
struct TaskDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let taskId: String
    /// Called after the task is deleted (e.g. to clear the selection).
    var onDeleted: () -> Void = {}

    @State private var task: TaskItem?
    @State private var areaName: String?
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var notFound = false
    @State private var tracked: TimeInterval = 0
    /// Whether the running timer is on this task.
    @State private var timerRunningHere = false

    var body: some View {
        Group {
            if let task {
                content(task)
            } else if notFound {
                ContentUnavailableView("Task not found", systemImage: "questionmark.square.dashed")
            } else {
                ProgressView()
            }
        }
        .task(id: "\(taskId)-\(appState.dataVersion)") { await load() }
    }

    private func content(_ task: TaskItem) -> some View {
        Form {
            Section {
                Text(task.title)
                    .font(.title3.bold())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("detailTitle")
                if let notes = task.notes {
                    Text(notes)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Status", value: task.status.isClosed ? "Done" : "Open")
                LabeledContent("Area", value: areaName ?? "None")
                LabeledContent("Planned day", value: task.plannedDay.map { DayText.relative($0) } ?? "Not planned")
                LabeledContent("Due", value: task.deadline.map { DayText.relative($0) } ?? "No due date")
                LabeledContent("Estimate", value: task.estimateMinutes.map(DurationText.format) ?? "None")
                    .accessibilityIdentifier("detailEstimate")
                LabeledContent("Priority", value: task.priority?.rawValue.capitalized ?? "None")
            }

            Section("Time") {
                LabeledContent("Tracked", value: TimeText.total(tracked))
                    .accessibilityIdentifier("detailTracked")
                Button {
                    toggleTimer(task)
                } label: {
                    Label(timerRunningHere ? "Stop Timer" : "Start Timer",
                          systemImage: timerRunningHere ? "stop.circle" : "play.circle")
                }
                .accessibilityIdentifier("detailTimer")
                Button {
                    toggleFocus(task)
                } label: {
                    Label(focusingHere ? "Stop Focus" : "Start Focus",
                          systemImage: focusingHere ? "stop.circle" : "brain.head.profile")
                }
                .disabled(task.status.isClosed && !focusingHere)
                .accessibilityIdentifier("detailFocus")
            }

            Section {
                LabeledContent("Created", value: task.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let doneAt = task.doneAt {
                    LabeledContent("Completed", value: doneAt.formatted(date: .abbreviated, time: .shortened))
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BregaTheme.Colors.destructive)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Task")
        .platformInlineNavigationBarTitle()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    toggle(task)
                } label: {
                    Label(task.status.isClosed ? "Reopen" : "Complete",
                          systemImage: task.status.isClosed ? "arrow.uturn.backward" : "checkmark.circle")
                }
                .accessibilityIdentifier("detailToggle")
                Button {
                    appState.taskEditor = .edit(task)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .keyboardShortcut("e", modifiers: .command)
                .accessibilityIdentifier("detailEdit")
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .accessibilityIdentifier("detailDelete")
            }
        }
        .confirmationDialog("Delete “\(task.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete(task) }
        }
    }

    private func load() async {
        do {
            task = try await appState.client.getTask(id: taskId)
            notFound = task == nil
            if let areaId = task?.areaId {
                areaName = try await appState.client.getArea(id: areaId)
                    .map { $0.isArchived ? "\($0.name) (archived)" : $0.name }
            } else {
                areaName = nil
            }
            // Time is secondary: a failure here shouldn't hide the task.
            tracked = (try? await appState.client.trackedTime(taskId: taskId)) ?? 0
            timerRunningHere = (try? await appState.client.currentTimer())?.taskId == taskId
        } catch {
            task = nil
            notFound = true
        }
    }

    private func toggle(_ task: TaskItem) {
        Task {
            do {
                if task.status.isClosed {
                    try await appState.client.reopenTask(id: task.id)
                } else {
                    try await appState.client.completeTask(id: task.id)
                }
                appState.dataDidChange()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Whether the active focus session is on this task.
    private var focusingHere: Bool { appState.activeFocus?.taskId == taskId }

    /// Start focus on this task (stopping any timer or other focus), or stop
    /// its focus session; the time so far is logged.
    private func toggleFocus(_ task: TaskItem) {
        Task {
            do {
                if let focus = appState.activeFocus, focus.taskId == task.id {
                    _ = try await appState.client.abortFocus(sid: focus.sid)
                    appState.dataDidChange()
                } else {
                    try await appState.startFocus(taskId: task.id)
                    appState.selectedSidebarItem = .timer
                }
            } catch {
                self.error = error.localizedDescription
                // e.g. the session ended meanwhile: show where it is now.
                appState.dataDidChange()
            }
        }
    }

    /// Start a timer on this task (stopping any other) or stop its timer.
    private func toggleTimer(_ task: TaskItem) {
        Task {
            do {
                if timerRunningHere {
                    _ = try await appState.client.stopTimer()
                } else {
                    _ = try await appState.client.startTimer(title: task.title, taskId: task.id)
                }
                appState.dataDidChange()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func delete(_ task: TaskItem) {
        Task {
            do {
                try await appState.client.deleteTask(id: task.id)
                appState.dataDidChange()
                onDeleted()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
