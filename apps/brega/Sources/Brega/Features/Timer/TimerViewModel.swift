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
    /// Title of the task the active session is on.
    var focusTaskTitle: String?
    var focusCycles: UInt32 = AppState.defaultFocusCycles
    private let beginFocus: @MainActor (String?, UInt32) async throws -> FocusSessionItem

    /// `beginFocus` starts a session (the app asks for notification
    /// permission first); by default it calls the client.
    init(
        client: any CoreClient,
        onChange: @escaping @MainActor () -> Void = {},
        beginFocus: (@MainActor (String?, UInt32) async throws -> FocusSessionItem)? = nil
    ) {
        self.client = client
        self.onChange = onChange
        self.beginFocus = beginFocus ?? { [client] taskId, cycles in
            try await client.startFocus(taskId: taskId, cycles: cycles)
        }
    }

    func load() async {
        isLoading = true
        error = nil
        do {
            currentBlock = try await client.currentTimer()
            recentBlocks = try await client.listTimeBlocks().filter { !$0.isRunning }
            totals = try await client.timeTotals(period)
            activeFocus = try await client.focusStatus()
            if let taskId = activeFocus?.taskId {
                focusTaskTitle = try await client.getTask(id: taskId)?.title
            } else {
                focusTaskTitle = nil
            }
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
        error = nil
        do {
            activeFocus = try await beginFocus(nil, focusCycles)
            focusTaskTitle = nil
            onChange()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func completeCycle() async { await focusCommand { try await self.client.completeFocusCycle(sid: $0) } }
    func skipBreak() async { await focusCommand { try await self.client.skipBreak(sid: $0) } }
    func pauseFocus() async { await focusCommand { try await self.client.pauseFocus(sid: $0) } }
    func resumeFocus() async { await focusCommand { try await self.client.resumeFocus(sid: $0) } }
    func abortFocus() async { await focusCommand { try await self.client.abortFocus(sid: $0) } }

    /// Run a command on the session shown. If it no longer fits (the phase
    /// ended meanwhile), show where the session is now.
    private func focusCommand(_ body: (UInt32) async throws -> FocusSessionItem) async {
        guard let sid = activeFocus?.sid else { return }
        error = nil
        do {
            let session = try await body(sid)
            activeFocus = session.state.isFinished ? nil : session
        } catch {
            activeFocus = try? await client.focusStatus()
        }
        onChange()
    }
}

