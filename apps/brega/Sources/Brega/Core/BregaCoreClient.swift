import Foundation
import BregaSwift

/// Production `CoreClient` backed by the real Rust core via
/// `BregaSwift.BregaWorkspace`.
///
/// Reads and writes go through the encrypted on-device SQLite vault. The
/// protocol addresses entities by their UUID `id`, while the core mutation
/// API keys off the short numeric `sid`; this actor maintains an id→sid map
/// (populated whenever it materialises records) and refreshes it on a miss.
///
/// It is an `actor` so the id→sid caches stay race-free; the `BregaWorkspace`
/// wrapper already serialises the underlying SQLite connection.
actor BregaCoreClient: CoreClient {

    private let workspace: BregaWorkspace
    private let pathValue: String

    private var taskSidById: [String: UInt32] = [:]
    private var habitSidById: [String: UInt32] = [:]

    init(workspace: BregaWorkspace) {
        self.workspace = workspace
        self.pathValue = workspace.path
    }

    /// Errors raised while bridging UUID ids to core SIDs.
    enum ClientError: Error {
        case taskNotFound(String)
        case habitNotFound(String)
        /// The calendar couldn't resolve the day or week (shouldn't happen).
        case noTimeWindow
    }

    // MARK: - Tasks

    func listTasks(filter: TaskFilter) async throws -> [TaskItem] {
        let items = try await workspace.listTasks().map(\.asModel)
        cache(tasks: items)
        let activeAreas = Set(try await workspace.listAreas().map(\.id))
        return items.applying(filter, activeAreaIds: activeAreas)
    }

    func getTask(id: String) async throws -> TaskItem? {
        let sid = try await resolveTaskSid(id)
        guard let task = try await workspace.getTask(sid: sid) else { return nil }
        let item = task.asModel
        taskSidById[item.id] = item.sid
        return item
    }

    func addTask(_ draft: TaskDraft) async throws -> TaskItem {
        let new = BregaNewTask(
            title: draft.title,
            notes: draft.notes,
            status: nil,
            projectId: nil,
            areaId: draft.areaId,
            headingId: nil,
            startDate: nil,
            deadline: draft.deadline?.description,
            scheduledFor: draft.plannedDay?.description,
            recurrence: nil,
            priority: draft.priority?.asBrega,
            evening: false,
            udas: "{}",
            tags: [],
            estimateMinutes: draft.estimateMinutes
        )
        let item = try await workspace.addTask(new).asModel
        taskSidById[item.id] = item.sid
        return item
    }

    func updateTask(_ task: TaskItem, to draft: TaskDraft) async throws -> TaskItem {
        let old = TaskDraft(task)
        var patch = BregaTaskPatch.empty
        if draft.title != old.title { patch.title = draft.title }
        if draft.notes != old.notes {
            patch.notes = draft.notes
            patch.clearNotes = draft.notes == nil
        }
        if draft.areaId != old.areaId {
            patch.areaId = draft.areaId
            patch.clearArea = draft.areaId == nil
        }
        if draft.plannedDay != old.plannedDay {
            patch.scheduledFor = draft.plannedDay?.description
            patch.clearScheduled = draft.plannedDay == nil
        }
        if draft.deadline != old.deadline {
            patch.deadline = draft.deadline?.description
            patch.clearDeadline = draft.deadline == nil
        }
        if draft.estimateMinutes != old.estimateMinutes {
            patch.estimateMinutes = draft.estimateMinutes
            patch.clearEstimate = draft.estimateMinutes == nil
        }
        if draft.priority != old.priority {
            patch.priority = draft.priority?.asBrega
            patch.clearPriority = draft.priority == nil
        }
        return try await modify(task.id, patch)
    }

    func planTask(id: String, day: Day?) async throws -> TaskItem {
        var patch = BregaTaskPatch.empty
        patch.scheduledFor = day?.description
        patch.clearScheduled = day == nil
        return try await modify(id, patch)
    }

    func assignTask(id: String, areaId: String?) async throws -> TaskItem {
        var patch = BregaTaskPatch.empty
        patch.areaId = areaId
        patch.clearArea = areaId == nil
        return try await modify(id, patch)
    }

    func completeTask(id: String) async throws {
        let sid = try await resolveTaskSid(id)
        try await workspace.setUTCOffset()
        _ = try await workspace.completeTask(sid: sid)
    }

    func reopenTask(id: String) async throws {
        var patch = BregaTaskPatch.empty
        patch.status = .pending
        _ = try await modify(id, patch)
    }

    func deleteTask(id: String) async throws {
        let sid = try await resolveTaskSid(id)
        try await workspace.deleteTask(sid: sid)
    }

    private func modify(_ id: String, _ patch: BregaTaskPatch) async throws -> TaskItem {
        let sid = try await resolveTaskSid(id)
        let item = try await workspace.modifyTask(sid: sid, patch: patch).asModel
        taskSidById[item.id] = item.sid
        return item
    }

    // MARK: - Areas

    func listAreas() async throws -> [AreaItem] {
        try await workspace.listAreas().map(\.asModel)
    }

    func addArea(name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem {
        try await workspace.addArea(
            BregaNewArea(name: name, color: nil, weeklyBudgetMinutes: weeklyBudgetMinutes)
        ).asModel
    }

    func updateArea(id: String, name: String, weeklyBudgetMinutes: UInt32?) async throws -> AreaItem {
        try await workspace.updateArea(
            id: id,
            patch: BregaAreaPatch(
                name: name,
                weeklyBudgetMinutes: weeklyBudgetMinutes,
                clearBudget: weeklyBudgetMinutes == nil
            )
        ).asModel
    }

    func getArea(id: String) async throws -> AreaItem? {
        try await workspace.getArea(id: id)?.asModel
    }

    func archiveArea(id: String) async throws {
        try await workspace.archiveArea(id: id)
    }

    // MARK: - Time tracking

    func startTimer(title: String, taskId: String?) async throws -> TimeBlockItem {
        let taskSid = try await resolveOptionalTaskSid(taskId)
        let new = BregaNewTimeBlock(
            title: title,
            taskSid: taskSid,
            projectId: nil,
            notes: nil
        )
        // It may stop a focus session and credit it on today's local date.
        try await workspace.setUTCOffset()
        return try await workspace.startTimer(new).asModel
    }

    func stopTimer() async throws -> TimeBlockItem? {
        guard let current = try await workspace.currentTimer() else { return nil }
        return try await workspace.stopTimer(sid: current.sid).asModel
    }

    func currentTimer() async throws -> TimeBlockItem? {
        try await workspace.currentTimer()?.asModel
    }

    func listTimeBlocks() async throws -> [TimeBlockItem] {
        try await workspace.listTimeBlocks().map(\.asModel)
    }

    func timeTotals(_ period: TimePeriod, containing date: Date, calendar: Calendar) async throws -> TimeTotals {
        let window: BregaTimeWindow? = switch period {
        case .today: .day(containing: date, calendar: calendar)
        case .thisWeek: .week(containing: date, calendar: calendar)
        }
        guard let window else { throw ClientError.noTimeWindow }
        return try await workspace.timeTotals(window).asModel
    }

    func trackedTime(taskId: String) async throws -> TimeInterval {
        let sid = try await resolveTaskSid(taskId)
        return TimeInterval(try await workspace.taskTrackedSeconds(taskSid: sid))
    }

    // MARK: - Weekly Review

    func weeklyReview(containing date: Date, calendar: Calendar) async throws -> WeeklyReview {
        guard let week = BregaReviewWeek.containing(date, calendar: calendar) else {
            throw ClientError.noTimeWindow
        }
        return try await workspace.weeklyReview(week).asModel
    }

    // MARK: - Focus

    func startFocus(taskId: String?, cycles: UInt32) async throws -> FocusSessionItem {
        let taskSid = try await resolveOptionalTaskSid(taskId)
        let new = BregaNewFocusSession(
            taskSid: taskSid,
            projectId: nil,
            plannedCycles: cycles,
            config: BregaDefaults.focusConfig
        )
        // It may stop a focus session and credit it on today's local date.
        try await workspace.setUTCOffset()
        return try await workspace.startFocus(new).asModel
    }

    func focusStatus() async throws -> FocusSessionItem? {
        try await workspace.setUTCOffset()
        return try await workspace.focusStatus()?.asModel
    }

    func completeFocusCycle(sid: UInt32) async throws -> FocusSessionItem {
        try await workspace.setUTCOffset()
        return try await workspace.completeFocusCycle(sid: sid).asModel
    }

    func skipBreak(sid: UInt32) async throws -> FocusSessionItem {
        try await workspace.setUTCOffset()
        return try await workspace.skipFocusBreak(sid: sid).asModel
    }

    func pauseFocus(sid: UInt32) async throws -> FocusSessionItem {
        try await workspace.setUTCOffset()
        return try await workspace.pauseFocus(sid: sid).asModel
    }

    func resumeFocus(sid: UInt32) async throws -> FocusSessionItem {
        try await workspace.setUTCOffset()
        return try await workspace.resumeFocus(sid: sid).asModel
    }

    func abortFocus(sid: UInt32) async throws -> FocusSessionItem {
        try await workspace.setUTCOffset()
        return try await workspace.abortFocus(sid: sid).asModel
    }

    func updateTimeZone() async throws {
        try await workspace.setUTCOffset()
    }

    // MARK: - Habits

    func listHabits(on day: Day) async throws -> [HabitItem] {
        let items = try await workspace.habitOverview(today: day.description).map { $0.asModel(day: day) }
        cache(habits: items)
        return items
    }

    func habit(id: String, on day: Day) async throws -> HabitItem? {
        let sid: UInt32
        do {
            sid = try await resolveHabitSid(id)
        } catch ClientError.habitNotFound {
            return nil
        }
        do {
            return try await workspace.habitStatus(sid: sid, today: day.description).asModel(day: day)
        } catch BregaError.NotFound {
            // Deleted since it was cached (e.g. on another device).
            habitSidById[id] = nil
            return nil
        }
    }

    func addHabit(title: String, identity: String?) async throws -> HabitItem {
        let new = BregaNewHabit(
            title: title,
            identity: identity,
            cue: nil,
            craving: nil,
            response: nil,
            reward: nil,
            direction: .build,
            cadence: BregaDefaults.dailyCadence,
            minimum: BregaDefaults.booleanMinimum,
            stackAfter: nil,
            stackDelayS: 0,
            areaId: nil,
            projectId: nil
        )
        let item = try await workspace.addHabit(new).asModel
        habitSidById[item.id] = item.sid
        return item
    }

    func logHabit(id: String, day: Day) async throws -> HabitItem {
        let sid = try await resolveHabitSid(id)
        return try await workspace.logHabitDay(sid: sid, day: day.description).asModel(day: day)
    }

    func undoHabit(id: String, day: Day) async throws -> HabitItem {
        let sid = try await resolveHabitSid(id)
        return try await workspace.undoHabitDay(sid: sid, day: day.description).asModel(day: day)
    }

    func archiveHabit(id: String) async throws {
        let sid = try await resolveHabitSid(id)
        try await workspace.archiveHabit(sid: sid)
    }

    func setHabitFocusCredit(id: String, enabled: Bool) async throws -> HabitItem {
        let sid = try await resolveHabitSid(id)
        return try await workspace.setHabitFocusCredit(sid: sid, enabled: enabled).asModel
    }

    // MARK: - Vault

    nonisolated func vaultPath() -> String { pathValue }

    /// Lock the underlying vault, zeroing key material.
    func lock() async throws {
        try await workspace.lock()
    }

    // MARK: - id → sid resolution

    private func cache(tasks: [TaskItem]) {
        for task in tasks { taskSidById[task.id] = task.sid }
    }

    private func cache(habits: [HabitItem]) {
        for habit in habits { habitSidById[habit.id] = habit.sid }
    }

    private func resolveTaskSid(_ id: String) async throws -> UInt32 {
        if let sid = taskSidById[id] { return sid }
        cache(tasks: try await workspace.listTasks().map(\.asModel))
        guard let sid = taskSidById[id] else { throw ClientError.taskNotFound(id) }
        return sid
    }

    private func resolveOptionalTaskSid(_ id: String?) async throws -> UInt32? {
        guard let id else { return nil }
        return try await resolveTaskSid(id)
    }

    private func resolveHabitSid(_ id: String) async throws -> UInt32 {
        if let sid = habitSidById[id] { return sid }
        cache(habits: try await workspace.listHabits().map(\.asModel))
        guard let sid = habitSidById[id] else { throw ClientError.habitNotFound(id) }
        return sid
    }
}
