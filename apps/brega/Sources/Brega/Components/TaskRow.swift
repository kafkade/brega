import SwiftUI

/// One task in a list: a completion checkbox, the title, and its planned
/// day, due date, estimate, and area.
struct TaskRow: View {
    let task: TaskItem
    var areaName: String?
    var today: Day = .today()
    var onToggleComplete: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BregaTheme.Spacing.sm) {
            Button(action: onToggleComplete) {
                Image(systemName: task.status.isClosed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.status.isClosed ? BregaTheme.Colors.success : .secondary)
            }
            .buttonStyle(.plain)
            // Named after its task, so it reads on its own in the VoiceOver
            // rotor's list of buttons.
            .accessibilityLabel(task.status.isClosed ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityIdentifier("complete-\(task.title)")

            VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) {
                HStack(spacing: BregaTheme.Spacing.xs) {
                    if let priority = task.priority, priority != .low {
                        PriorityBadge(priority: priority)
                    }
                    Text(task.title)
                        .strikethrough(task.status.isClosed)
                        .foregroundStyle(task.status.isClosed ? .secondary : .primary)
                }
                if !details.isEmpty {
                    HStack(spacing: BregaTheme.Spacing.sm) {
                        ForEach(details, id: \.text) { detail in
                            Label(detail.text, systemImage: detail.icon)
                                .foregroundStyle(detail.color)
                        }
                    }
                    .font(.caption)
                    .labelStyle(.titleAndIcon)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, BregaTheme.Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("task-\(task.title)")
    }

    private struct Detail {
        let text: String
        let icon: String
        let color: Color
    }

    private var details: [Detail] {
        var out: [Detail] = []
        if let day = task.plannedDay, !task.status.isClosed {
            out.append(Detail(
                text: DayText.relative(day, today: today),
                icon: "calendar",
                color: day < today ? BregaTheme.Colors.warning : .secondary
            ))
        }
        if let due = task.deadline, !task.status.isClosed {
            out.append(Detail(
                text: "Due \(DayText.relative(due, today: today))",
                icon: "flag",
                color: due < today ? BregaTheme.Colors.destructive
                    : due == today ? BregaTheme.Colors.warning : .secondary
            ))
        }
        if let minutes = task.estimateMinutes {
            out.append(Detail(text: DurationText.format(minutes), icon: "hourglass", color: .secondary))
        }
        if let areaName {
            out.append(Detail(text: areaName, icon: "square.stack", color: .secondary))
        }
        return out
    }
}

/// Short labels for days relative to today.
enum DayText {
    static func relative(_ day: Day, today: Day = .today()) -> String {
        if day == today { return "Today" }
        if day == today.adding(days: 1) { return "Tomorrow" }
        if day == today.adding(days: -1) { return "Yesterday" }
        let date = day.date()
        if day.year == today.year {
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
