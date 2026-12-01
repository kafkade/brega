import SwiftUI

/// A task list (Today, Inbox, Upcoming, Logbook, or one area) with
/// selection for the detail pane.
struct TaskListView: View {
    @Environment(AppState.self) private var appState

    let filter: TaskFilter
    @Binding var selectedTaskId: String?

    @State private var tasks: [TaskItem] = []
    @State private var areas: [AreaItem] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var pendingDelete: TaskItem?
    /// Part of the reload key, so Today and Upcoming move on at midnight.
    @State private var today = Day.today()
    @Environment(\.scenePhase) private var scenePhase

    private var areaNames: [String: String] {
        Dictionary(uniqueKeysWithValues: areas.map { ($0.id, $0.name) })
    }

    var body: some View {
        Group {
            if !loaded {
                ProgressView()
            } else if tasks.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .navigationTitle(title)
        .safeAreaInset(edge: .bottom) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(BregaTheme.Colors.destructive)
                    .padding(BregaTheme.Spacing.sm)
            }
        }
        .task(id: "\(filter)-\(appState.dataVersion)-\(today)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .today() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in today = .today() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { today = .today() } }
        .refreshable { await load() }
        .confirmationDialog(
            "Delete “\(pendingDelete?.title ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let task = pendingDelete { perform { try await appState.client.deleteTask(id: task.id) } }
            }
        }
    }

    // MARK: - List

    private var list: some View {
        #if os(macOS)
        List(selection: $selectedTaskId) { listContent }
            .accessibilityIdentifier("taskList")
        #else
        List { listContent }
            .accessibilityIdentifier("taskList")
        #endif
    }

    @ViewBuilder
    private var listContent: some View {
            if case .area(let id) = filter, let area = areas.first(where: { $0.id == id }) {
                Section {
                    AreaSummary(area: area, tasks: tasks)
                }
            }
            Section {
                ForEach(tasks) { task in
                    row(task)
                }
            }
    }

    @ViewBuilder
    private func row(_ task: TaskItem) -> some View {
        let showArea: Bool = { if case .area = filter { false } else { true } }()
        #if os(macOS)
        TaskRow(
            task: task,
            areaName: showArea ? task.areaId.flatMap { areaNames[$0] } : nil,
            onToggleComplete: { toggle(task) }
        )
        .tag(task.id)
        .draggable(TaskTransferable(taskId: task.id))
        .contextMenu { menu(task) }
        #else
        NavigationLink(value: task.id) {
            TaskRow(
                task: task,
                areaName: showArea ? task.areaId.flatMap { areaNames[$0] } : nil,
                onToggleComplete: { toggle(task) }
            )
        }
        .contextMenu { menu(task) }
        .swipeActions(edge: .leading) {
            Button { toggle(task) } label: {
                Label(task.status.isClosed ? "Reopen" : "Done", systemImage: "checkmark")
            }
            .tint(BregaTheme.Colors.success)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { pendingDelete = task } label: {
                Label("Delete", systemImage: "trash")
            }
            Button { plan(task, .today()) } label: {
                Label("Today", systemImage: "calendar")
            }
            .tint(BregaTheme.Colors.accent)
        }
        #endif
    }

    @ViewBuilder
    private func menu(_ task: TaskItem) -> some View {
        Button("Edit…") { appState.taskEditor = .edit(task) }
        Button(task.status.isClosed ? "Reopen" : "Complete") { toggle(task) }
        if !task.status.isClosed {
            Divider()
            Button("Plan for Today") { plan(task, .today()) }
            Button("Plan for Tomorrow") { plan(task, Day.today().adding(days: 1)) }
            if task.plannedDay != nil {
                Button("Clear Planned Day") { plan(task, nil) }
            }
            Menu("Move to Area") {
                Button("None") { assign(task, nil) }
                ForEach(areas) { area in
                    Button(area.name) { assign(task, area.id) }
                }
            }
        }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = task }
    }

    // MARK: - Empty states

    @ViewBuilder
    private var emptyState: some View {
        switch filter {
        case .today:
            ContentUnavailableView(
                "Nothing planned for today",
                systemImage: "sun.max",
                description: Text(Self.todayHint)
            )
        case .inbox:
            ContentUnavailableView(
                "Inbox is empty",
                systemImage: "tray",
                description: Text("New tasks without a planned day or area land here.")
            )
        case .upcoming:
            ContentUnavailableView(
                "Nothing planned ahead",
                systemImage: "calendar",
                description: Text("Tasks planned after today appear here.")
            )
        case .logbook:
            ContentUnavailableView(
                "No completed tasks",
                systemImage: "book.closed",
                description: Text("Completed tasks appear here.")
            )
        case .area(let id):
            VStack(spacing: BregaTheme.Spacing.lg) {
                if let area = areas.first(where: { $0.id == id }) {
                    AreaSummary(area: area, tasks: [])
                        .padding(.horizontal)
                }
                ContentUnavailableView(
                    "No open tasks",
                    systemImage: "square.stack",
                    description: Text(Self.areaHint)
                )
            }
        }
    }

    #if os(macOS)
    private static let todayHint = "Plan tasks for today, or add one with ⌘N."
    private static let areaHint = "Add a task to this area, or drag one here."
    #else
    private static let todayHint = "Plan tasks for today, or add one with +."
    private static let areaHint = "Add a task to this area with +."
    #endif

    private var title: String {
        switch filter {
        case .today: "Today"
        case .inbox: "Inbox"
        case .upcoming: "Upcoming"
        case .logbook: "Logbook"
        case .area(let id): areas.first(where: { $0.id == id })?.name ?? "Area"
        }
    }

    // MARK: - Actions

    private func load() async {
        do {
            async let t = appState.client.listTasks(filter: filter)
            async let a = appState.client.listAreas()
            (tasks, areas) = try await (t, a)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }

    private func toggle(_ task: TaskItem) {
        perform {
            if task.status.isClosed {
                try await appState.client.reopenTask(id: task.id)
            } else {
                try await appState.client.completeTask(id: task.id)
            }
        }
    }

    private func plan(_ task: TaskItem, _ day: Day?) {
        perform { _ = try await appState.client.planTask(id: task.id, day: day) }
    }

    private func assign(_ task: TaskItem, _ areaId: String?) {
        perform { _ = try await appState.client.assignTask(id: task.id, areaId: areaId) }
    }

    private func perform(_ body: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await body()
                appState.dataDidChange()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// An area's weekly budget and its open tasks' planned estimates.
struct AreaSummary: View {
    let area: AreaItem
    let tasks: [TaskItem]

    var body: some View {
        let estimated = tasks.compactMap(\.estimateMinutes).reduce(0, +)
        let unestimated = tasks.filter { $0.estimateMinutes == nil }.count
        VStack(alignment: .leading, spacing: BregaTheme.Spacing.xs) {
            LabeledContent("Weekly budget") {
                Text(area.weeklyBudgetMinutes.map { "\(DurationText.format($0)) / week" } ?? "No budget")
            }
            .accessibilityIdentifier("areaBudget")
            if !tasks.isEmpty {
                LabeledContent("Open tasks") {
                    Text(estimated > 0
                        ? "\(tasks.count) · \(DurationText.format(estimated)) estimated"
                        : "\(tasks.count)")
                }
                if unestimated > 0 {
                    Text("\(unestimated) without an estimate")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
