import Foundation

/// Dependency boundary between SwiftUI views and the Rust core.
///
/// In production, `BregaCoreClient` wraps `CoreActor` → UniFFI.
/// While locked, `LockedCoreClient` throws for every call.
protocol CoreClient: Sendable {

     // MARK: Tasks
    func listTasks(filter: TaskFilter) async throws -> [TaskItem]
    func getTask(id: String) async throws -> TaskItem?
    func addTask(_ draft: TaskDraft) async throws -> TaskItem
    /// Apply the fields that differ between `task` and `draft`; unchanged
    /// fields are left as stored (e.g. a planned day with a time).
    func updateTask(_ task: TaskItem, to draft: TaskDraft) async throws -> TaskItem
    /// Set (or clear, with `nil`) only the planned day.
    func planTask(id: String, day: Day?) async throws -> TaskItem
    /// Set (or clear) only the area.
    func assignTask(id: String, areaId: String?) async throws -> TaskItem
    func completeTask(id: String) async throws
    /// Undo completion: back to an open task.
    func reopenTask(id: String) async throws
    func deleteTask(id: String) async throws

    // MARK: Areas
    /// Active (not archived) areas.
    func listAreas() async throws -> [AreaItem]
    /// Any area by id, including archived ones (`isArchived`).
    func getArea(id: String) async throws -> AreaItem?
    func addArea(name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem
    /// Rename and set (or clear, with `nil`) the weekly budget.
    func updateArea(id: String, name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem
    /// Archive an area. Its tasks keep it (for history); unplanned open ones
    /// show in the Inbox.
    func archiveArea(id: String) async throws

   // MARK: Time tracking
    /// Start a timer, stopping the running one first (at most one runs).
    func startTimer(title: String, taskId: String?) async throws -> TimeBlockItem
    func stopTimer() async throws -> TimeBlockItem?
    func currentTimer() async throws -> TimeBlockItem?
    func listTimeBlocks() async throws -> [TimeBlockItem]
    /// Tracked time in the `period` containing `date`, in `calendar`'s time
    /// zone; a running timer counts up to `date`.
    func timeTotals(_ period: TimePeriod, containing date: Date, calendar: Calendar) async throws -> TimeTotals
    /// All time tracked on a task, a running timer counting up to now.
    func trackedTime(taskId: String) async throws -> TimeInterval

    // MARK: Weekly Review
    /// The Weekly Review for the ISO week containing `date`, in `calendar`'s
    /// time zone (R-12). Running timers count up to `date`.
    func weeklyReview(containing date: Date, calendar: Calendar) async throws -> WeeklyReview

    // MARK: Focus
    /// Start a focus session, stopping any running timer or focus session.
    func startFocus(taskId: String?, cycles: UInt32) async throws -> FocusSessionItem
    /// The active session, brought up to now by the core: a work interval
    /// that ran out completes at its deadline and its time is logged.
    func focusStatus() async throws -> FocusSessionItem?
    // Commands name the session shown, so a stale tap can't act on another.
    func completeFocusCycle(sid: UInt32) async throws -> FocusSessionItem
    func skipBreak(sid: UInt32) async throws -> FocusSessionItem
    func pauseFocus(sid: UInt32) async throws -> FocusSessionItem
    func resumeFocus(sid: UInt32) async throws -> FocusSessionItem
    func abortFocus(sid: UInt32) async throws -> FocusSessionItem
    /// Tell the core the device's current UTC offset (for the habit day).
    func updateTimeZone() async throws

    // MARK: Habits
    /// Active habits as of the local `day`: done that day, streaks.
    func listHabits(on day: Day) async throws -> [HabitItem]
    /// One habit as of the local `day`; `nil` if unknown.
    func habit(id: String, on day: Day) async throws -> HabitItem?
    /// A new daily habit to build.
    func addHabit(title: String, identity: String?) async throws -> HabitItem
    /// Mark a habit done on `day` (once per day; again changes nothing).
    func logHabit(id: String, day: Day) async throws -> HabitItem
    /// Undo `day`: no longer done, however it was logged.
    func undoHabit(id: String, day: Day) async throws -> HabitItem
    func archiveHabit(id: String) async throws
    /// Opt a habit in or out of focus credit (habits to build only).
    func setHabitFocusCredit(id: String, enabled: Bool) async throws -> HabitItem

    // MARK: Vault
    func vaultPath() -> String
}

extension CoreClient {
    /// This week's review, in the device's time zone.
    func weeklyReview() async throws -> WeeklyReview {
        try await weeklyReview(containing: Date(), calendar: .current)
    }

    /// Tracked time in the current `period`, in the device's time zone.
    func timeTotals(_ period: TimePeriod) async throws -> TimeTotals {
        try await timeTotals(period, containing: Date(), calendar: .current)
    }
}
