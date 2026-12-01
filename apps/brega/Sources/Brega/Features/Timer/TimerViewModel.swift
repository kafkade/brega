import SwiftUI

@Observable
@MainActor
final class TimerViewModel {
    private let client: any CoreClient
    /// Called after a timer starts or stops, so other screens reload.
    private let onChange: @MainActor () -> Void

    enum Mode: String, CaseIterable {
        case timer = "Timer"
        case focus = "Focus"
    }

    var mode: Mode = .timer
    var isLoading = false
    var error: String?

    // Timer state
    var currentBlock: TimeBlockItem?
    var recentBlocks: [TimeBlockItem] = []
    var newTimerTitle = ""
    var period: TimePeriod = .today
    var totals: TimeTotals = .empty

    // Focus state
    var activeFocus: FocusSessionItem?
    var focusCycles: UInt32 = 4

    init(client: any CoreClient, onChange: @escaping @MainActor () -> Void = {}) {
        self.client = client
        self.onChange = onChange
    }

    func load() async {
        isLoading = true
        error = nil
        do {
            currentBlock = try await client.currentTimer()
            recentBlocks = try await client.listTimeBlocks().filter { !$0.isRunning }
            totals = try await client.timeTotals(period)
            activeFocus = try await client.focusStatus()
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    /// Reload only the totals (period change, or a running timer ticking).
    func loadTotals() async {
        do {
            totals = try await client.timeTotals(period)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Timer actions

    /// Start a free-standing timer titled by `newTimerTitle`. Stops the
    /// running timer, if any.
    func startTimer() async {
        let title = newTimerTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        await start(title: title, taskId: nil)
        if error == nil { newTimerTitle = "" }
    }

    /// Start a timer on a task. Stops the running timer, if any.
    func startTimer(taskId: String, title: String) async {
        await start(title: title, taskId: taskId)
    }

    private func start(title: String, taskId: String?) async {
        error = nil
        do {
            currentBlock = try await client.startTimer(title: title, taskId: taskId)
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stopTimer() async {
        error = nil
        do {
            if try await client.stopTimer() != nil {
                currentBlock = nil
                onChange()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Focus actions

    func startFocus() async {
        do {
            activeFocus = try await client.startFocus(taskId: nil, cycles: focusCycles)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func completeCycle() async {
        do { activeFocus = try await client.completeFocusCycle() } catch { self.error = error.localizedDescription }
    }

    func skipBreak() async {
        do { activeFocus = try await client.skipBreak() } catch { self.error = error.localizedDescription }
    }

    func pauseFocus() async {
        do { activeFocus = try await client.pauseFocus() } catch { self.error = error.localizedDescription }
    }

    func resumeFocus() async {
        do { activeFocus = try await client.resumeFocus() } catch { self.error = error.localizedDescription }
    }

    func abortFocus() async {
        do {
            _ = try await client.abortFocus()
            activeFocus = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
