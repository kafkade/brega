import Foundation

/// Which tasks each list shows, and in what order. Pure, so it is tested
/// without the core.
extension Array where Element == TaskItem {

    /// `activeAreaIds`: areas that aren't archived. Unplanned open tasks in
    /// any other area go to the Inbox so they stay reachable.
    func applying(_ filter: TaskFilter, today: Day = .today(), activeAreaIds: Set<String>) -> [TaskItem] {
        switch filter {
        case .today:
            return self.filter { task in
                task.isOpen
                    && ((task.plannedDay.map { $0 <= today } ?? false)
                        || (task.deadline.map { $0 <= today } ?? false))
            }
            .sorted(by: Self.byPlanThenPriority)
        case .inbox:
            return self.filter { task in
                task.isOpen && task.plannedDay == nil
                    && (task.areaId.map { !activeAreaIds.contains($0) } ?? true)
            }
                .sorted(by: Self.byPriorityThenCreated)
        case .upcoming:
            return self.filter { task in
                task.isOpen && (task.plannedDay.map { $0 > today } ?? false)
            }
            .sorted(by: Self.byPlanThenPriority)
        case .logbook:
            return self.filter { $0.status.isClosed }
                .sorted { ($0.doneAt ?? $0.modifiedAt) > ($1.doneAt ?? $1.modifiedAt) }
        case .area(let id):
            return self.filter { $0.isOpen && $0.areaId == id }
                .sorted(by: Self.byPlanThenPriority)
        }
    }

    /// Planned day (unplanned last), then priority, then creation.
    private static func byPlanThenPriority(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch (a.plannedDay, b.plannedDay) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return byPriorityThenCreated(a, b)
        }
    }

    private static func byPriorityThenCreated(_ a: TaskItem, _ b: TaskItem) -> Bool {
        let pa = a.priority.map { Priority.allCases.firstIndex(of: $0)! } ?? -1
        let pb = b.priority.map { Priority.allCases.firstIndex(of: $0)! } ?? -1
        if pa != pb { return pa > pb }
        return a.createdAt < b.createdAt
    }
}
