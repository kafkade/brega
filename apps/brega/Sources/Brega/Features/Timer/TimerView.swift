import SwiftUI

/// Time tracking and focus session view.
///
/// Toggle between simple timer mode and Pomodoro focus mode.
struct TimerView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: TimerViewModel?
    /// The focus ring grows with text size, up to what fits on a phone.
    @ScaledMetric(relativeTo: .largeTitle) private var scaledRing: CGFloat = 220
    private var ringSize: CGFloat { min(scaledRing, 320) }

    var body: some View {
        Group {
            if let vm = viewModel {
                contentView(vm: vm)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Timer")
        .task(id: appState.dataVersion) {
            let vm = viewModel ?? TimerViewModel(
                client: appState.client,
                onChange: { [appState] in appState.dataDidChange() },
                beginFocus: { [appState] taskId, cycles in
                    try await appState.startFocus(taskId: taskId, cycles: cycles)
                }
            )
            viewModel = vm
            await vm.load()
        }
        .task(id: viewModel?.currentBlock?.id) {
            // Keep totals current while a timer runs.
            guard let vm = viewModel, vm.currentBlock != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await vm.loadTotals()
            }
        }
        .refreshable {
            await viewModel?.load()
        }
    }

    @ViewBuilder
    private func contentView(vm: TimerViewModel) -> some View {
        VStack(spacing: 0) {
            // Mode picker
            Picker("Mode", selection: Binding(
                get: { vm.mode },
                set: { vm.mode = $0 }
            )) {
                ForEach(TimerViewModel.Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding()

            switch vm.mode {
            case .timer:
                timerContent(vm: vm)
            case .focus:
                focusContent(vm: vm)
            }
        }
    }

    // MARK: - Timer mode

    @ViewBuilder
    private func timerContent(vm: TimerViewModel) -> some View {
        List {
            if let block = vm.currentBlock {
                Section("Running") {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        TimeBlockRow(block: block)
                    }
                    .accessibilityIdentifier("runningTimer")

                    Button("Stop", role: .destructive) {
                        Task { await vm.stopTimer() }
                    }
                    .foregroundStyle(BregaTheme.Colors.destructive)
                    .accessibilityIdentifier("stopTimer")
                }
            }

            Section(vm.currentBlock == nil ? "Start Timer" : "Switch To") {
                HStack {
                    TextField("What are you working on?", text: Binding(
                        get: { vm.newTimerTitle },
                        set: { vm.newTimerTitle = $0 }
                    ), axis: .vertical)
                    .onSubmit { Task { await vm.startTimer() } }
                    .accessibilityIdentifier("timerTitle")

                    Button {
                        Task { await vm.startTimer() }
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                    }
                    .disabled(vm.newTimerTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Start timer")
                    .accessibilityHint("Starts a timer for the entered work and stops the running one.")
                    .accessibilityIdentifier("startTimer")
                }
            }

            if let error = vm.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BregaTheme.Colors.destructive)
            }

            totalsSections(vm: vm)

            if !vm.recentBlocks.isEmpty {
                Section("Recent") {
                    ForEach(vm.recentBlocks.prefix(10)) { block in
                        TimeBlockRow(block: block)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func totalsSections(vm: TimerViewModel) -> some View {
        Section {
            Picker("Period", selection: Binding(
                get: { vm.period },
                set: { newValue in
                    vm.period = newValue
                    Task { await vm.loadTotals() }
                }
            )) {
                ForEach(TimePeriod.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("totalsPeriod")

            LabeledContent("Total", value: TimeText.total(vm.totals.total))
                .font(.headline)
                .accessibilityIdentifier("totalTracked")
        } header: {
            Text("Tracked")
        }

        if !vm.totals.areas.isEmpty {
            Section("By Area") {
                ForEach(vm.totals.areas) { row in
                    LabeledContent(row.name ?? "No area", value: TimeText.total(row.seconds))
                }
            }
        }

        if !vm.totals.tasks.isEmpty {
            Section("By Task") {
                ForEach(vm.totals.tasks) { row in
                    HStack {
                        LabeledContent(row.title ?? "No task", value: TimeText.total(row.seconds))
                        if let taskId = row.taskId, let title = row.title,
                           vm.currentBlock?.taskId != taskId {
                            Button {
                                Task { await vm.startTimer(taskId: taskId, title: title) }
                            } label: {
                                Image(systemName: "play.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Start timer on \(title)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Focus mode

    @ViewBuilder
    private func focusContent(vm: TimerViewModel) -> some View {
        if let session = vm.activeFocus {
            activeFocusView(session: session, vm: vm)
        } else {
            startFocusView(vm: vm)
        }
    }

    @ViewBuilder
    private func startFocusView(vm: TimerViewModel) -> some View {
        // Scrolls, so large text sizes wrap instead of being cut off.
        ScrollView {
        VStack(spacing: BregaTheme.Spacing.xl) {
            Image(systemName: "brain.head.profile")
                .font(.system(.largeTitle).weight(.light))
                .imageScale(.large)
                .foregroundStyle(BregaTheme.Colors.focusWork)
                .accessibilityHidden(true)

            Text("Focus Session")
                .font(.title2)
                .bold()

            Stepper(
                vm.focusCycles == 1 ? "1 interval" : "\(vm.focusCycles) intervals",
                value: Binding(
                    get: { Int(vm.focusCycles) },
                    set: { vm.focusCycles = UInt32($0) }
                ),
                in: 1...8
            )
            .padding(.horizontal, BregaTheme.Spacing.xxl)
            .accessibilityIdentifier("focusIntervals")

            Text("25 min focus · 5 min break · 15 min after every 4th")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                Task { await vm.startFocus() }
            } label: {
                Text("Start Focus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, BregaTheme.Spacing.xxl)
            .accessibilityIdentifier("startFocus")

            Text("To focus on a task, start it from the task's details.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let error = vm.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(BregaTheme.Colors.destructive)
            }
        }
        .padding(.vertical, BregaTheme.Spacing.xxl)
        .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func activeFocusView(session: FocusSessionItem, vm: TimerViewModel) -> some View {
        ScrollView {
        VStack(spacing: BregaTheme.Spacing.xl) {
            if let title = vm.focusTaskTitle {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("focusTask")
            }

            // AppState reloads when the work interval ends (the core logs it
            // at its deadline and starts the break).
            TimelineView(.periodic(from: .now, by: 1)) { context in
                countdown(session: session, now: context.date)
            }

            Text("Interval \(min(session.completedCycles + 1, session.plannedCycles)) of \(session.plannedCycles)")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            // Side by side, or stacked when large text doesn't fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BregaTheme.Spacing.lg) { focusButtons(session: session, vm: vm) }
                VStack(spacing: BregaTheme.Spacing.md) { focusButtons(session: session, vm: vm) }
            }

            if appState.focusAlertsFailed {
                Label("Couldn't schedule the end-of-focus alert.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if appState.focusAlertsDenied {
                Label("Notifications are off, so brega can't alert you when a phase ends.", systemImage: "bell.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding()
        .padding(.vertical, BregaTheme.Spacing.xl)
        }
    }

    /// The focus controls for the session's state.
    @ViewBuilder
    private func focusButtons(session: FocusSessionItem, vm: TimerViewModel) -> some View {
        switch session.state {
        case .working:
            Button("Pause") { Task { await vm.pauseFocus() } }
                .buttonStyle(.bordered)
                .tint(.primary)
                .accessibilityIdentifier("pauseFocus")
            Button("Done Early") { Task { await vm.completeCycle() } }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Ends this focus interval now and logs the time so far.")
        case .shortBreak, .longBreak:
            Button("Start Next Focus") { Task { await vm.skipBreak() } }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("startNextFocus")
        case .paused:
            Button("Resume") { Task { await vm.resumeFocus() } }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("resumeFocus")
        case .completed, .aborted:
            EmptyView()
        }

        Button("Stop", role: .destructive) { Task { await vm.abortFocus() } }
            .buttonStyle(.bordered)
            .tint(BregaTheme.Colors.destructive)
            .accessibilityHint("Ends the focus session and logs the time so far.")
            .accessibilityIdentifier("stopFocus")
    }

    private func countdown(session: FocusSessionItem, now: Date) -> some View {
        let remaining = session.remaining(at: now)
        let progress = session.phaseLength > 0 ? 1 - remaining / session.phaseLength : 0
        let breakOver = session.isOnBreak && session.state != .paused && remaining == 0
        return ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 12)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(focusColor(for: session.state), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: BregaTheme.Spacing.xs) {
                Text(breakOver ? "Break's over" : focusLabel(for: session.state))
                    .font(.headline)
                    .foregroundStyle(focusColor(for: session.state))
                Text(Self.clock(remaining))
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .monospacedDigit()
            }
            .padding(BregaTheme.Spacing.xl)
            // Large text sizes still fit inside the ring; VoiceOver reads
            // the time from the accessibility value.
            .minimumScaleFactor(0.5)
            .lineLimit(1)
        }
        .frame(width: ringSize, height: ringSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(focusLabel(for: session.state))
        .accessibilityValue("\(Self.clock(remaining)) left")
        .accessibilityIdentifier("focusCountdown")
    }

    /// `m:ss`, rounding up so the display reaches 0:00 exactly at the end.
    static func clock(_ remaining: TimeInterval) -> String {
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func focusColor(for state: FocusState) -> Color {
        switch state {
        case .working: BregaTheme.Colors.focusWork
        case .shortBreak, .longBreak: BregaTheme.Colors.focusBreak
        case .paused: BregaTheme.Colors.timerPaused
        case .aborted: BregaTheme.Colors.destructive
        case .completed: BregaTheme.Colors.success
        }
    }

    private func focusLabel(for state: FocusState) -> String {
        switch state {
        case .working: "Working"
        case .shortBreak: "Short Break"
        case .longBreak: "Long Break"
        case .paused: "Paused"
        case .aborted: "Stopped"
        case .completed: "Done!"
        }
    }
}
