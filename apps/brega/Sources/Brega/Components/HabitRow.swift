import SwiftUI

/// A habit row: title, current and best streak, and a check for today.
struct HabitRow: View {
    let habit: HabitItem
    /// Log today, or undo it when it's already done.
    var onToggle: (() -> Void)?

    var body: some View {
        HStack(spacing: BregaTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) {
                Text(habit.title)
                    .font(.body)

                if let identity = habit.identity {
                    Text(identity)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .italic()
                }

                HStack(spacing: BregaTheme.Spacing.sm) {
                    Label("\(habit.streakCurrent)", systemImage: "flame.fill")
                        .font(.caption)
                        .foregroundStyle(habit.streakCurrent > 0 ? .orange : .secondary)
                        .accessibilityLabel("Current streak: \(habit.streakCurrent) days")
                        .accessibilityIdentifier("habitStreak")

                    Text("Best \(habit.streakBest)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Best streak: \(habit.streakBest) days")

                    Label("Lv.\(habit.level)", systemImage: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .accessibilityLabel("Level \(habit.level)")
                }
            }

            Spacer()

            if habit.trackable {
                Button {
                    onToggle?()
                } label: {
                    Image(systemName: habit.doneToday ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(habit.doneToday ? BregaTheme.Colors.habitBuild : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(habit.doneToday ? "Done today" : "Not done today")
                .accessibilityHint(habit.doneToday ? "Undoes today." : "Marks the habit done today.")
                .accessibilityIdentifier("habitToggle")
            }
        }
        .padding(.vertical, BregaTheme.Spacing.xxs)
    }
}
