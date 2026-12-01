import SwiftUI

/// Time tracking and focus session view.
///
/// Toggle between simple timer mode and Pomodoro focus mode.
struct TimerView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: TimerViewModel?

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
            let vm = viewModel ?? TimerViewModel(client: appState.client) { [appState] in
                appState.dataDidChange()
            }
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
                    .accessibilityIdentifier("stopTimer")
                }
            }

            Section(vm.currentBlock == nil ? "Start Timer" : "Switch To") {
                HStack {
                    TextField("What are you working on?", text: Binding(
                        get: { vm.newTimerTitle },
                        set: { vm.newTimerTitle = $0 }
                    ))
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
        VStack(spacing: BregaTheme.Spacing.xl) {
            Spacer()

            Image(systemName: "brain.head.profile")
                .font(.system(size: 60))
                .foregroundStyle(BregaTheme.Colors.focusWork)
                .accessibilityHidden(true)

            Text("Focus Session")
                .font(.title2)
                .bold()

            Stepper(
                "Cycles: \(vm.focusCycles)",
                value: Binding(
                    get: { Int(vm.focusCycles) },
                    set: { vm.focusCycles = UInt32($0) }
                ),
                in: 1...8
            )
            .padding(.horizontal, BregaTheme.Spacing.xxl)

            Text("25 min work · 5 min break · 15 min long break")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                Task { await vm.startFocus() }
            } label: {
                Text("Start Focus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, BregaTheme.Spacing.xxl)

            Spacer()
        }
    }

    @ViewBuilder
    private func activeFocusView(session: FocusSessionItem, vm: TimerViewModel) -> some View {
        VStack(spacing: BregaTheme.Spacing.xl) {
            Spacer()

            // State indicator
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 12)
                    .frame(width: 200, height: 200)

                Circle()
                    .trim(
                        from: 0,
                        to: Double(session.completedCycles) / max(Double(session.plannedCycles), 1)
                    )
                    .stroke(
                        focusColor(for: session.state),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round)
                    )
                    .frame(width: 200, height: 200)
                    .rotationEffect(.degrees(-90))

                VStack(spacing: BregaTheme.Spacing.xs) {
                    Text(focusLabel(for: session.state))
                        .font(.headline)
                        .foregroundStyle(focusColor(for: session.state))

                    Text("\(session.completedCycles)/\(session.plannedCycles)")
                        .font(.title)
                        .bold()
                        .monospacedDigit()

                    Text("cycles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Focus progress")
            .accessibilityValue("\(session.completedCycles) of \(session.plannedCycles) cycles completed while \(focusLabel(for: session.state)).")

            // Action buttons
            HStack(spacing: BregaTheme.Spacing.lg) {
                switch session.state {
                case .working:
                    Button("Pause") { Task { await vm.pauseFocus() } }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Pause focus")
                        .accessibilityHint("Pauses the current focus session.")
                    Button("Complete Cycle") { Task { await vm.completeCycle() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Complete cycle")
                        .accessibilityHint("Completes the current work cycle and advances the focus session.")
                case .shortBreak, .longBreak:
                    Button("Skip Break") { Task { await vm.skipBreak() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Skip break")
                        .accessibilityHint("Ends the current break and moves to the next focus cycle.")
                case .paused:
                    Button("Resume") { Task { await vm.resumeFocus() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Resume focus")
                        .accessibilityHint("Resumes the paused focus session.")
                case .completed, .aborted:
                    EmptyView()
                }

                Button("Abort", role: .destructive) { Task { await vm.abortFocus() } }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Abort focus session")
                    .accessibilityHint("Ends the focus session without completing the remaining cycles.")
            }

            Spacer()
        }
        .padding()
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
        case .aborted: "Aborted"
        case .completed: "Done!"
        }
    }
}
