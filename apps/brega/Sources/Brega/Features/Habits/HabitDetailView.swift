import SwiftUI

/// A habit's details: done today, current and best streak, focus credit,
/// and archive. Loads by id, so it stays current after changes and at
/// midnight.
struct HabitDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let habitId: String

    @State private var habit: HabitItem?
    @State private var notFound = false
    @State private var confirmArchive = false
    @State private var error: String?
    /// The streak ring grows with the text inside it.
    @ScaledMetric(relativeTo: .title) private var ringSize: CGFloat = 120

    var body: some View {
        Group {
            if let habit {
                content(habit)
            } else if notFound {
                ContentUnavailableView("Habit not found", systemImage: "questionmark.square.dashed")
            } else if let error {
                ContentUnavailableView("Couldn't load the habit", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .task(id: "\(habitId)-\(appState.dataVersion)-\(appState.today)") { await load() }
    }

    private func content(_ habit: HabitItem) -> some View {
        List {
            Section {
                VStack(spacing: BregaTheme.Spacing.lg) {
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 8)
                            .frame(width: ringSize, height: ringSize)
                        Circle()
                            .trim(from: 0, to: min(Double(habit.streakCurrent) / max(Double(habit.streakBest), 1), 1.0))
                            .stroke(BregaTheme.Colors.habitBuild, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .frame(width: ringSize, height: ringSize)
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 2) {
                            Text("\(habit.streakCurrent)")
                                .font(.title)
                                .bold()
                                .monospacedDigit()
                            // Not .caption2: it stays 11 pt from the smallest
                            // text size up to the default, which Xcode 26's
                            // audit reports as partial Dynamic Type support.
                            Text(habit.streakCurrent == 1 ? "day streak" : "days streak")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Current streak: \(habit.streakCurrent) days")
                    .accessibilityIdentifier("detailStreak")

                    if let identity = habit.identity {
                        Text(identity)
                            .font(.subheadline)
                            .italic()
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            if habit.trackable {
                Section {
                    Toggle("Done today", isOn: Binding(get: { habit.doneToday }, set: { _ in toggleToday(habit) }))
                        .accessibilityIdentifier("detailDoneToday")
                }
            }

            Section("Stats") {
                LabeledContent("Current streak", value: "\(habit.streakCurrent) days")
                LabeledContent("Best streak", value: "\(habit.streakBest) days")
                LabeledContent("Days done", value: "\(habit.xp)")
                LabeledContent("Level", value: "\(habit.level) — \(habit.levelName)")
            }

            if habit.direction == .build && habit.archivedAt == nil {
                Section {
                    Toggle("Focus sessions count toward this habit", isOn: Binding(
                        get: { habit.focusCredit },
                        set: { setFocusCredit(habit, $0) }
                    ))
                    .accessibilityIdentifier("habitFocusCredit")
                } footer: {
                    Text("Any focus time logs this habit for the day, unless it's already logged.")
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BregaTheme.Colors.destructive)
            }

            if habit.archivedAt == nil {
                Section {
                    Button("Archive Habit", role: .destructive) { confirmArchive = true }
                        .foregroundStyle(BregaTheme.Colors.destructive)
                        .accessibilityIdentifier("archiveHabit")
                }
            }
        }
        .navigationTitle(habit.title)
        .confirmationDialog("Archive “\(habit.title)”?", isPresented: $confirmArchive, titleVisibility: .visible) {
            Button("Archive", role: .destructive) { archive(habit) }
        } message: {
            Text("It leaves your list. Its history is kept.")
        }
    }

    private func load() async {
        do {
            let loaded = try await appState.client.habit(id: habitId, on: appState.today)
            guard !Task.isCancelled else { return }
            habit = loaded
            notFound = loaded == nil
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func toggleToday(_ habit: HabitItem) {
        guard let day = habit.day else { return }
        guard day == .today() else {
            // The day changed since this loaded: show today instead.
            Task { await appState.becameActive() }
            return
        }
        run {
            self.habit = habit.doneToday
                ? try await appState.client.undoHabit(id: habit.id, day: day)
                : try await appState.client.logHabit(id: habit.id, day: day)
        }
    }

    private func setFocusCredit(_ habit: HabitItem, _ enabled: Bool) {
        run { _ = try await appState.client.setHabitFocusCredit(id: habit.id, enabled: enabled) }
    }

    private func archive(_ habit: HabitItem) {
        run {
            try await appState.client.archiveHabit(id: habit.id)
            dismiss()
        }
    }

    /// Run a change; on success other screens (and this one) reload.
    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await body()
                error = nil
                appState.dataDidChange()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
