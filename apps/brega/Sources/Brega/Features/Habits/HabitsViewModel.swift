import SwiftUI

@Observable
@MainActor
final class HabitsViewModel {
    private let client: any CoreClient
    /// Called after a change, so other screens reload.
    private let onChange: @MainActor () -> Void

    var habits: [HabitItem] = []
    var isLoading = false
    var error: String?
    /// Only the latest load publishes (a refresh and a day change can overlap).
    private var loadGeneration = 0

    init(client: any CoreClient, onChange: @escaping @MainActor () -> Void = {}) {
        self.client = client
        self.onChange = onChange
    }

    /// Load active habits as of the local `day`.
    func load(day: Day) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        let result: Result<[HabitItem], Error>
        do {
            result = .success(try await client.listHabits(on: day))
        } catch {
            result = .failure(error)
        }
        guard generation == loadGeneration else { return }
        switch result {
        case .success(let loaded): habits = loaded
        case .failure(let failure): error = failure.localizedDescription
        }
        isLoading = false
    }

    /// Mark the habit done on the day shown, or undo that day if it's done.
    /// If the day changed since the row was loaded (midnight, a new time
    /// zone), the list reloads for today instead.
    func toggle(_ habit: HabitItem, today: Day = .today()) async {
        guard let day = habit.day else { return }
        guard day == today else {
            await load(day: today)
            onChange()
            return
        }
        error = nil
        do {
            let updated = habit.doneToday
                ? try await client.undoHabit(id: habit.id, day: day)
                : try await client.logHabit(id: habit.id, day: day)
            replace(updated)
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func add(title: String, identity: String?) async -> Bool {
        error = nil
        do {
            _ = try await client.addHabit(title: title, identity: identity)
            onChange()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func archive(_ habit: HabitItem) async {
        error = nil
        do {
            try await client.archiveHabit(id: habit.id)
            habits.removeAll { $0.id == habit.id }
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func replace(_ habit: HabitItem) {
        if let i = habits.firstIndex(where: { $0.id == habit.id }) { habits[i] = habit }
    }
}
