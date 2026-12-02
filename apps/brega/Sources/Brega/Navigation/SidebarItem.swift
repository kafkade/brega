import SwiftUI

/// A sidebar destination on the Mac, and a navigation value on iPhone.
///
/// Uses stable IDs (not full model objects) to avoid stale equality after reloads.
enum SidebarItem: Hashable, Sendable {

    // Task lists
    case today
    case inbox
    case upcoming
    case logbook
    case area(id: String)

    // Other sections
    case habits
    case timer
    case review
    case settings

    /// The task list this item shows, if any.
    var taskFilter: TaskFilter? {
        switch self {
        case .today: .today
        case .inbox: .inbox
        case .upcoming: .upcoming
        case .logbook: .logbook
        case .area(let id): .area(id: id)
        case .habits, .timer, .review, .settings: nil
        }
    }

    var title: String {
        switch self {
        case .today: "Today"
        case .inbox: "Inbox"
        case .upcoming: "Upcoming"
        case .logbook: "Logbook"
        case .area: "Area"
        case .habits: "Habits"
        case .timer: "Timer"
        case .review: "Weekly Review"
        case .settings: "Settings"
        }
    }

    var icon: String {
        switch self {
        case .today: "sun.max.fill"
        case .inbox: "tray.fill"
        case .upcoming: "calendar"
        case .logbook: "book.closed.fill"
        case .area: "square.stack"
        case .habits: "flame.fill"
        case .timer: "timer"
        case .review: "chart.bar.doc.horizontal"
        case .settings: "gear"
        }
    }

    /// The task lists in the Views section, reachable with ⌘1–⌘4.
    static let views: [SidebarItem] = [.today, .inbox, .upcoming, .logbook]
}
