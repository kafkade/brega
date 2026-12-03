import SwiftUI

/// Task priority: one, two, or three exclamation marks (Low, Medium,
/// High), so it reads without color too.
struct PriorityBadge: View {
    let priority: Priority

    private var color: Color {
        switch priority {
        case .high: BregaTheme.Colors.priorityHigh
        case .medium: BregaTheme.Colors.priorityMedium
        case .low: BregaTheme.Colors.priorityLow
        }
    }

    private var symbol: String {
        switch priority {
        case .high: "exclamationmark.3"
        case .medium: "exclamationmark.2"
        case .low: "exclamationmark"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.caption.weight(.bold))
            .foregroundStyle(color)
            .accessibilityLabel("\(priority.accessibilityName) priority")
    }
}

private extension Priority {
    var accessibilityName: String {
        switch self {
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low"
        }
    }
}
