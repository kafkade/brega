import SwiftUI

/// Daily habits: check one off for today, see its streak (R-06).
struct HabitsView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: HabitsViewModel?
    @State private var showingNewHabit = false
    @State private var archiving: HabitItem?

    var body: some View {
        Group {
            if let vm = viewModel {
                contentView(vm: vm)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Habits")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingNewHabit = true
                } label: {
                    Label("New Habit", systemImage: "plus")
                }
                .accessibilityIdentifier("newHabit")
            }
        }
        .sheet(isPresented: $showingNewHabit) {
            if let vm = viewModel { NewHabitView(viewModel: vm) }
        }
        // Reload after changes elsewhere (e.g. focus logging a habit) and
        // when the local day changes.
        .task(id: "\(appState.dataVersion)-\(appState.today)") {
            let vm = viewModel ?? HabitsViewModel(client: appState.client) { [appState] in
                appState.dataDidChange()
            }
            viewModel = vm
            await vm.load(day: appState.today)
        }
        .refreshable {
            await viewModel?.load(day: appState.today)
        }
        .confirmationDialog(
            "Archive “\(archiving?.title ?? "")”?",
            isPresented: Binding(get: { archiving != nil }, set: { if !$0 { archiving = nil } }),
            titleVisibility: .visible
        ) {
            Button("Archive", role: .destructive) {
                if let habit = archiving { Task { await viewModel?.archive(habit) } }
            }
        } message: {
            Text("It leaves your list. Its history is kept.")
        }
    }

    @ViewBuilder
    private func contentView(vm: HabitsViewModel) -> some View {
        if vm.isLoading && vm.habits.isEmpty {
            ProgressView("Loading...")
        } else if vm.habits.isEmpty {
            ContentUnavailableView {
                Label("No habits", systemImage: "flame")
            } description: {
                Text("Add a habit to do every day and build a streak.")
            } actions: {
                Button("New Habit") { showingNewHabit = true }
            }
        } else {
            List {
                if let error = vm.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BregaTheme.Colors.destructive)
                }
                ForEach(vm.habits) { habit in
                    NavigationLink(value: HabitRoute(id: habit.id)) {
                        HabitRow(habit: habit) {
                            Task {
                                // Past midnight since this loaded: move to today first.
                                if habit.day != .today() { await appState.becameActive() }
                                await vm.toggle(habit)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Archive", systemImage: "archivebox") { archiving = habit }
                            .tint(.gray)
                    }
                    .contextMenu {
                        Button("Archive", systemImage: "archivebox") { archiving = habit }
                    }
                }
            }
            .navigationDestination(for: HabitRoute.self) { route in
                HabitDetailView(habitId: route.id)
            }
        }
    }
}

/// Navigation to a habit's details by id, so they load live.
struct HabitRoute: Hashable {
    let id: String
}

/// Create a daily habit to build.
private struct NewHabitView: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: HabitsViewModel

    @State private var title = ""
    @State private var identity = ""
    @State private var saving = false
    @SwiftUI.FocusState private var titleFocused: Bool

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Habit", text: $title, prompt: Text("Read 10 pages"))
                        .focused($titleFocused)
                        .onSubmit(save)
                        .accessibilityIdentifier("habitTitle")
                    TextField("Identity (optional)", text: $identity, prompt: Text("I'm a reader"), axis: .vertical)
                } footer: {
                    Text("Do it every day. Check it off to build a streak.")
                }
                if let error = viewModel.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BregaTheme.Colors.destructive)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Habit")
            .platformInlineNavigationBarTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .disabled(trimmedTitle.isEmpty || saving)
                        .accessibilityIdentifier("saveHabit")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 240)
        #endif
        .onAppear { titleFocused = true }
    }

    private func save() {
        guard !trimmedTitle.isEmpty, !saving else { return }
        saving = true
        let identityText = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if await viewModel.add(title: trimmedTitle, identity: identityText.isEmpty ? nil : identityText) {
                dismiss()
            }
            saving = false
        }
    }
}
