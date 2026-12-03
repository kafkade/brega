import SwiftUI

/// The Weekly Review (R-12): per area for this ISO week, the budget against
/// time tracked and time planned, and signals worth a look. It shows what
/// the core computed; it doesn't prescribe what to do about it.
struct WeeklyReviewView: View {
    @Environment(AppState.self) private var appState

    @State private var review: WeeklyReview?
    @State private var error: String?

    var body: some View {
        Group {
            if let review {
                content(review)
            } else if let error {
                ContentUnavailableView("Couldn't load the review", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Weekly Review")
        // Reload after changes and when a new day (or week) starts.
        .task(id: "\(appState.dataVersion)-\(appState.today)") { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder
    private func content(_ review: WeeklyReview) -> some View {
        if review.rows.isEmpty {
            ContentUnavailableView(
                "Nothing to review yet",
                systemImage: "chart.bar.doc.horizontal",
                description: Text("Add areas with weekly budgets, estimate tasks, and plan them for this week.")
            )
        } else {
            List {
                Section {
                    ForEach(review.rows) { row in
                        ReviewRow(row: row)
                    }
                } header: {
                    Text("Week of \(review.monday.date().formatted(.dateTime.day().month(.wide)))")
                        .accessibilityIdentifier("reviewWeek")
                }
            }
        }
    }

    private func load() async {
        do {
            let loaded = try await appState.client.weeklyReview()
            guard !Task.isCancelled else { return }
            review = loaded
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

/// One area's week.
private struct ReviewRow: View {
    let row: WeeklyReview.Row

    private var title: String { row.name ?? "No area" }

    var body: some View {
        VStack(alignment: .leading, spacing: BregaTheme.Spacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading
                    Spacer()
                    budget
                }
                VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) {
                    heading
                    budget
                }
            }

            measure(label: "Tracked", value: TimeText.total(row.tracked), share: row.trackedShare)
            measure(label: "Planned", value: plannedText, share: row.plannedShare)

            let signals = self.signals
            if !signals.isEmpty {
                VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) { signalLabels(signals) }
            }
        }
        .padding(.vertical, BregaTheme.Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review-\(title)")
    }

    private var heading: some View {
        HStack {
            Text(title).font(.headline)
            if row.isArchived {
                Text("Archived")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var budget: some View {
        Text(row.budgetMinutes.map { "\(DurationText.format($0)) budget" } ?? "No budget")
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private var plannedText: String {
        let minutes = DurationText.format(UInt32(clamping: row.plannedMinutes))
        let tasks = row.plannedTasks == 1 ? "1 task" : "\(row.plannedTasks) tasks"
        return "\(minutes) · \(tasks)"
    }

    /// A figure, with a bar against the budget when there is one.
    private func measure(label: String, value: String, share: Double?) -> some View {
        VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) {
            // Label and value side by side, or stacked at large text sizes
            // so neither breaks mid-word.
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(label).foregroundStyle(.secondary)
                    Spacer()
                    figures(value: value, share: share)
                }
                VStack(alignment: .leading, spacing: BregaTheme.Spacing.xxs) {
                    Text(label).foregroundStyle(.secondary)
                    figures(value: value, share: share)
                }
            }
            .font(.subheadline)
            if let share {
                ProgressView(value: min(share, 1))
                    .tint(share > 1 ? BregaTheme.Colors.destructive : BregaTheme.Colors.accent)
                    .accessibilityHidden(true)
            }
        }
    }

    private func figures(value: String, share: Double?) -> some View {
        HStack {
            Text(value).monospacedDigit()
            if let share {
                Text(share.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption)
                    .foregroundStyle(share > 1 ? BregaTheme.Colors.destructive : .secondary)
                    .monospacedDigit()
            }
        }
    }

    /// Signals worth a look; only the ones that apply.
    private var signals: [(text: String, icon: String)] {
        var out: [(text: String, icon: String)] = []
        if row.nothingPlanned { out.append(("Nothing planned", "calendar.badge.exclamationmark")) }
        if row.overdue > 0 { out.append(("\(row.overdue) overdue", "exclamationmark.circle")) }
        if row.slipped > 0 { out.append(("\(row.slipped) slipped", "arrow.uturn.forward")) }
        if row.unestimated > 0 { out.append(("\(row.unestimated) without estimate", "questionmark.circle")) }
        if row.highPriorityUnplanned > 0 {
            out.append(("\(row.highPriorityUnplanned) high priority not planned", "flag"))
        }
        return out
    }

    @ViewBuilder
    private func signalLabels(_ signals: [(text: String, icon: String)]) -> some View {
        ForEach(signals, id: \.text) { signal in
            Label(signal.text, systemImage: signal.icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
