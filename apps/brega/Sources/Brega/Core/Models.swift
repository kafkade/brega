import Foundation

// MARK: - Enums

enum TaskStatus: String, Sendable, CaseIterable {
    case inbox, pending, started, done, cancelled, someday

    /// Done or cancelled.
    var isClosed: Bool { self == .done || self == .cancelled }
}

enum Priority: String, Codable, Sendable, CaseIterable, Comparable {
    case low, medium, high

    static func < (lhs: Priority, rhs: Priority) -> Bool {
        let order: [Priority] = [.low, .medium, .high]
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }
}

enum FocusState: String, Codable, Sendable {
    case working, shortBreak, longBreak, paused, aborted, completed

    var isFinished: Bool { self == .aborted || self == .completed }
}

enum HabitDirection: String, Codable, Sendable {
    case build, breakHabit
}

// MARK: - Task

struct TaskItem: Identifiable, Hashable, Sendable {
    let id: String
    let sid: UInt32
    var title: String
    var notes: String?
    var status: TaskStatus
    var areaId: String?
    /// The day the user plans to work on it.
    var plannedDay: Day?
    /// Due date.
    var deadline: Day?
    var estimateMinutes: UInt32?
    var priority: Priority?
    let createdAt: Date
    var modifiedAt: Date
    var doneAt: Date?

    /// Not done, cancelled, or set aside for someday.
    var isOpen: Bool { !status.isClosed && status != .someday }
}

/// Every user-editable field of a task: the input for creating one and the
/// full new state when editing one (`nil` clears a field).
struct TaskDraft: Equatable, Sendable {
    var title: String
    var notes: String?
    var areaId: String?
    var plannedDay: Day?
    var deadline: Day?
    var estimateMinutes: UInt32?
    var priority: Priority?

    init(
        title: String = "", notes: String? = nil, areaId: String? = nil,
        plannedDay: Day? = nil, deadline: Day? = nil, estimateMinutes: UInt32? = nil,
        priority: Priority? = nil
    ) {
        self.title = title; self.notes = notes; self.areaId = areaId
        self.plannedDay = plannedDay; self.deadline = deadline
        self.estimateMinutes = estimateMinutes; self.priority = priority
    }

    init(_ task: TaskItem) {
        self.init(
            title: task.title, notes: task.notes, areaId: task.areaId,
            plannedDay: task.plannedDay, deadline: task.deadline,
            estimateMinutes: task.estimateMinutes, priority: task.priority
        )
    }
}

// MARK: - Area

struct AreaItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var color: String?
    /// Weekly time budget in minutes; `nil` means no budget.
    var weeklyBudgetMinutes: UInt32?
    let createdAt: Date
    var isArchived = false
}

// MARK: - Time Block

struct TimeBlockItem: Identifiable, Hashable, Sendable {
    let id: String
    let sid: UInt32
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var taskId: String?
    var notes: String?
    var billable: Bool

    var isRunning: Bool { endedAt == nil }

    var duration: TimeInterval {
        let end = endedAt ?? Date()
        return end.timeIntervalSince(startedAt)
    }
}

// MARK: - Time totals

/// The period a time total covers, in the device's time zone.
enum TimePeriod: String, CaseIterable, Sendable {
    /// The local calendar day.
    case today
    /// The ISO week (Monday to Sunday).
    case thisWeek

    var title: String {
        switch self {
        case .today: "Today"
        case .thisWeek: "This Week"
        }
    }
}

/// Tracked time in a period, computed by the core (R-04).
struct TimeTotals: Equatable, Sendable {
    struct TaskTime: Identifiable, Equatable, Sendable {
        /// `nil` for timers without a task.
        let taskId: String?
        /// The task title, or `nil` for timers without a task.
        let title: String?
        let areaId: String?
        let seconds: TimeInterval
        var id: String { taskId ?? "" }
    }

    struct AreaTime: Identifiable, Equatable, Sendable {
        /// `nil` for time not in an area.
        let areaId: String?
        let name: String?
        let seconds: TimeInterval
        var id: String { areaId ?? "" }
    }

    var total: TimeInterval
    /// Most time first.
    var tasks: [TaskTime]
    /// Most time first.
    var areas: [AreaTime]

    static let empty = TimeTotals(total: 0, tasks: [], areas: [])
}

// MARK: - Weekly Review

/// The Weekly Review for one ISO week, computed by the core (R-12).
struct WeeklyReview: Equatable, Sendable {
    /// One area's week. Archived areas appear only with activity; the "No
    /// area" row (`areaId == nil`) last, only with activity.
    struct Row: Identifiable, Equatable, Sendable {
        let areaId: String?
        let name: String?
        let isArchived: Bool
        /// Weekly budget, minutes; `nil` means no budget.
        let budgetMinutes: UInt32?
        /// Time tracked this week (timers and focus).
        let tracked: TimeInterval
        /// Sum of estimates of open tasks planned this week, minutes.
        let plannedMinutes: UInt64
        /// Open tasks planned this week.
        let plannedTasks: UInt32
        /// Open tasks planned this week without an estimate.
        let unestimated: UInt32
        /// Open tasks past their due date.
        let overdue: UInt32
        /// Open tasks moved to a later day at least twice.
        let slipped: UInt32
        /// No open task planned this week.
        let nothingPlanned: Bool
        /// Open high-priority tasks without a planned day.
        let highPriorityUnplanned: UInt32

        var id: String { areaId ?? "" }

        /// Tracked time as a share of the budget (1 = on budget).
        var trackedShare: Double? {
            guard let budget = budgetMinutes, budget > 0 else { return nil }
            return tracked / (Double(budget) * 60)
        }

        /// Planned estimates as a share of the budget.
        var plannedShare: Double? {
            guard let budget = budgetMinutes, budget > 0 else { return nil }
            return Double(plannedMinutes) / Double(budget)
        }
    }

    /// Monday of the week.
    let monday: Day
    let rows: [Row]
}

// MARK: - Focus Session

struct FocusSessionItem: Identifiable, Hashable, Sendable {
    let id: String
    let sid: UInt32
    var startedAt: Date
    var endedAt: Date?
    var taskId: String?
    var plannedCycles: UInt32
    var completedCycles: UInt32
    var state: FocusState
    var workMinutes: UInt32
    var shortBreakMinutes: UInt32
    var longBreakMinutes: UInt32
    var cyclesBeforeLongBreak: UInt32 = 4
    /// When the running phase ends; `nil` while paused or finished.
    var phaseEndsAt: Date?
    /// Time left in the phase when read (frozen while paused).
    var remainingWhenRead: TimeInterval = 0
    /// Full length of the phase.
    var phaseLength: TimeInterval = 0
    /// The phase a paused session resumes into.
    var pausedPhase: FocusState?

    /// The phase the session is in, or returns to when paused.
    var phase: FocusState { state == .paused ? (pausedPhase ?? .working) : state }

    var isOnBreak: Bool { phase == .shortBreak || phase == .longBreak }

    /// Whether the current work interval is the last one planned.
    var isLastInterval: Bool { completedCycles + 1 >= plannedCycles }

    /// Time left in the phase at `date`, never negative.
    func remaining(at date: Date) -> TimeInterval {
        guard let end = phaseEndsAt else { return remainingWhenRead }
        return max(0, end.timeIntervalSince(date))
    }
}

// MARK: - Habit

struct HabitItem: Identifiable, Hashable, Sendable {
    let id: String
    let sid: UInt32
    var title: String
    var identity: String?
    var direction: HabitDirection
    var level: UInt32
    var xp: UInt32
    var streakCurrent: UInt32
    var streakBest: UInt32
    var levelName: String
    var areaId: String?
    let createdAt: Date
    var archivedAt: Date?
    /// Whether focus time logs this habit (at most once a day).
    var focusCredit = false
    /// An active daily habit to build, logged by day. Others (made in the
    /// CLI) only show their figures.
    var trackable = false
    /// Done on `day`.
    var doneToday = false
    /// The local day the figures are for; logging and undo target it.
    var day: Day?
}

struct HabitEntryItem: Identifiable, Sendable {
    let id: String
    let habitId: String
    var occurredAt: Date
    var notes: String?
    var slip: Bool
}

// MARK: - Lists

/// The task lists the app shows.
enum TaskFilter: Hashable, Sendable {
    /// Open tasks planned for, or due, today or earlier.
    case today
    /// Open tasks with no planned day and no (active) area: not yet sorted.
    case inbox
    /// Open tasks planned after today.
    case upcoming
    /// Completed tasks, most recent first.
    case logbook
    /// Open tasks in one area.
    case area(id: String)
}
