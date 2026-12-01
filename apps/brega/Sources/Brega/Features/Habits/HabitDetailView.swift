import SwiftUI

/// Habit detail view — shows identity, streak, level, and stats.
struct HabitDetailView: View {
    @Environment(AppState.self) private var appState
    let habit: HabitItem

    @State private var focusCredit: Bool?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                VStack(spacing: BregaTheme.Spacing.lg) {
                    // Streak ring
                    ZStack {
                        Circle()
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 8)
                            .frame(width: 120, height: 120)

                        Circle()
                            .trim(from: 0, to: min(Double(habit.streakCurrent) / max(Double(habit.streakBest), 1), 1.0))
                            .stroke(
                                habit.direction == .build
                                    ? BregaTheme.Colors.habitBuild
                                    : BregaTheme.Colors.habitBreak,
                                style: StrokeStyle(lineWidth: 8, lineCap: .round)
                            )
                            .frame(width: 120, height: 120)
                            .rotationEffect(.degrees(-90))

                        VStack(spacing: 2) {
                            Text("\(habit.streakCurrent)")
                                .font(.title)
                                .bold()
                                .monospacedDigit()
                            Text("day streak")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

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

            Section("Stats") {
                LabeledContent("Level", value: "Lv.\(habit.level) — \(habit.levelName)")
                LabeledContent("XP", value: "\(habit.xp)")
                LabeledContent("Current streak", value: "\(habit.streakCurrent) days")
                LabeledContent("Best streak", value: "\(habit.streakBest) days")
                LabeledContent("Direction", value: habit.direction == .build ? "Build" : "Break")
            }

            if habit.direction == .build {
                Section {
                    Toggle("Focus sessions count toward this habit", isOn: Binding(
                        get: { focusCredit ?? habit.focusCredit },
                        set: { setFocusCredit($0) }
                    ))
                    .accessibilityIdentifier("habitFocusCredit")
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(BregaTheme.Colors.destructive)
                    }
                } footer: {
                    Text("Any focus time logs this habit for the day, unless it's already logged.")
                }
            }
        }
        .navigationTitle(habit.title)
    }

    private func setFocusCredit(_ enabled: Bool) {
        let previous = focusCredit ?? habit.focusCredit
        focusCredit = enabled
        Task {
            do {
                focusCredit = try await appState.client.setHabitFocusCredit(id: habit.id, enabled: enabled).focusCredit
                error = nil
                appState.dataDidChange()
            } catch {
                focusCredit = previous
                self.error = error.localizedDescription
            }
        }
    }
}
