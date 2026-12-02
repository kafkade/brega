import Foundation

/// Sentinel `CoreClient` used while the vault is locked.
///
/// Every operation throws ``CoreClientError/vaultLocked`` so that no UI code
/// path silently falls back to mock data when the vault isn't open. Reads that
/// the locked UI performs (none, in practice — locked state shows
/// `VaultSetupView`) fail loudly instead of returning fixtures.
struct LockedCoreClient: CoreClient {

    func listTasks(filter: TaskFilter) async throws -> [TaskItem] { throw CoreClientError.vaultLocked }
    func getTask(id: String) async throws -> TaskItem? { throw CoreClientError.vaultLocked }
    func addTask(_ draft: TaskDraft) async throws -> TaskItem { throw CoreClientError.vaultLocked }
    func updateTask(_ task: TaskItem, to draft: TaskDraft) async throws -> TaskItem { throw CoreClientError.vaultLocked }
    func planTask(id: String, day: Day?) async throws -> TaskItem { throw CoreClientError.vaultLocked }
    func assignTask(id: String, areaId: String?) async throws -> TaskItem { throw CoreClientError.vaultLocked }
    func completeTask(id: String) async throws { throw CoreClientError.vaultLocked }
    func reopenTask(id: String) async throws { throw CoreClientError.vaultLocked }
    func deleteTask(id: String) async throws { throw CoreClientError.vaultLocked }

    func listAreas() async throws -> [AreaItem] { throw CoreClientError.vaultLocked }
    func addArea(name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem { throw CoreClientError.vaultLocked }
    func updateArea(id: String, name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem { throw CoreClientError.vaultLocked }
    func archiveArea(id: String) async throws { throw CoreClientError.vaultLocked }
    func getArea(id: String) async throws -> AreaItem? { throw CoreClientError.vaultLocked }

    func startTimer(title: String, taskId: String?) async throws -> TimeBlockItem { throw CoreClientError.vaultLocked }
    func stopTimer() async throws -> TimeBlockItem? { throw CoreClientError.vaultLocked }
    func currentTimer() async throws -> TimeBlockItem? { throw CoreClientError.vaultLocked }
    func listTimeBlocks() async throws -> [TimeBlockItem] { throw CoreClientError.vaultLocked }
    func timeTotals(_ period: TimePeriod, containing date: Date, calendar: Calendar) async throws -> TimeTotals { throw CoreClientError.vaultLocked }
    func trackedTime(taskId: String) async throws -> TimeInterval { throw CoreClientError.vaultLocked }

    func weeklyReview(containing date: Date, calendar: Calendar) async throws -> WeeklyReview { throw CoreClientError.vaultLocked }
    func startFocus(taskId: String?, cycles: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func focusStatus() async throws -> FocusSessionItem? { throw CoreClientError.vaultLocked }
    func completeFocusCycle(sid: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func skipBreak(sid: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func pauseFocus(sid: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func resumeFocus(sid: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func abortFocus(sid: UInt32) async throws -> FocusSessionItem { throw CoreClientError.vaultLocked }
    func updateTimeZone() async throws { throw CoreClientError.vaultLocked }
    func setHabitFocusCredit(id: String, enabled: Bool) async throws -> HabitItem { throw CoreClientError.vaultLocked }

    func listHabits(on day: Day) async throws -> [HabitItem] { throw CoreClientError.vaultLocked }
    func habit(id: String, on day: Day) async throws -> HabitItem? { throw CoreClientError.vaultLocked }
    func addHabit(title: String, identity: String?) async throws -> HabitItem { throw CoreClientError.vaultLocked }
    func logHabit(id: String, day: Day) async throws -> HabitItem { throw CoreClientError.vaultLocked }
    func undoHabit(id: String, day: Day) async throws -> HabitItem { throw CoreClientError.vaultLocked }
    func archiveHabit(id: String) async throws { throw CoreClientError.vaultLocked }

    func vaultPath() -> String { "" }
}

/// Errors surfaced by the app-level `CoreClient` layer.
enum CoreClientError: LocalizedError {
    case vaultLocked

    var errorDescription: String? {
        switch self {
        case .vaultLocked:
            return "The vault is locked. Unlock it to continue."
        }
    }
}
