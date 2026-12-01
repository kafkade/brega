import SwiftUI

/// Create or edit a task: title, notes, area, planned day, due date,
/// estimate, and priority.
struct TaskEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let request: TaskEditorRequest

    @State private var draft = TaskDraft()
    @State private var estimateText = ""
    @State private var areas: [AreaItem] = []
    @State private var error: String?
    @State private var isSaving = false
    @SwiftUI.FocusState private var titleFocused: Bool

    private var isNew: Bool { if case .new = request { true } else { false } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                        .font(.headline)
                        .focused($titleFocused)
                        .accessibilityIdentifier("taskTitle")
                    TextField("Notes", text: notesBinding, axis: .vertical)
                        .lineLimit(2...6)
                }

                Section {
                    Picker("Area", selection: $draft.areaId) {
                        Text("None").tag(String?.none)
                        ForEach(areas) { area in
                            Text(area.isArchived ? "\(area.name) (archived)" : area.name).tag(String?.some(area.id))
                        }
                    }
                    .accessibilityIdentifier("taskArea")

                    OptionalDayPicker(title: "Planned day", day: $draft.plannedDay, identifier: "plannedDay")
                    OptionalDayPicker(title: "Due date", day: $draft.deadline, identifier: "dueDate")
                }

                Section {
                    LabeledContent("Estimate") {
                        TextField("Estimate", text: $estimateText, prompt: Text("e.g. 45m, 1h30m"))
                            .multilineTextAlignment(.trailing)
                            .labelsHidden()
                            .platformTextInputAutocapitalizationNever()
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("taskEstimate")
                    }
                    if let message = estimateError {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(BregaTheme.Colors.destructive)
                            .accessibilityIdentifier("estimateError")
                    }
                    Picker("Priority", selection: $draft.priority) {
                        Text("None").tag(Priority?.none)
                        Text("Low").tag(Priority?.some(.low))
                        Text("Medium").tag(Priority?.some(.medium))
                        Text("High").tag(Priority?.some(.high))
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(BregaTheme.Colors.destructive)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New Task" : "Edit Task")
            .platformInlineNavigationBarTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { Task { await save() } }
                        .disabled(!canSave)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("saveTask")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
        .task {
            switch request {
            case .new(let initial): draft = initial
            case .edit(let task): draft = TaskDraft(task)
            }
            estimateText = draft.estimateMinutes.map(DurationText.format) ?? ""
            areas = (try? await appState.client.listAreas()) ?? []
            // Keep a task's archived area selectable so editing doesn't hide it;
            // archived areas aren't offered otherwise.
            if let id = draft.areaId, !areas.contains(where: { $0.id == id }),
               let current = try? await appState.client.getArea(id: id) {
                areas.append(current)
            }
            titleFocused = true
        }
    }

    private var notesBinding: Binding<String> {
        Binding(
            get: { draft.notes ?? "" },
            set: { draft.notes = $0.isEmpty ? nil : $0 }
        )
    }

    /// `nil` when the estimate is empty or valid.
    private var estimateError: String? {
        let text = estimateText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if case .failure(let e) = DurationText.parse(text) { return e.message }
        return nil
    }

    private var canSave: Bool {
        !draft.title.trimmingCharacters(in: .whitespaces).isEmpty && estimateError == nil && !isSaving
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }
        var final = draft
        final.title = draft.title.trimmingCharacters(in: .whitespaces)
        let text = estimateText.trimmingCharacters(in: .whitespaces)
        final.estimateMinutes = text.isEmpty ? nil : try? DurationText.parse(text).get()
        do {
            switch request {
            case .new: _ = try await appState.client.addTask(final)
            case .edit(let task): _ = try await appState.client.updateTask(task, to: final)
            }
            appState.dataDidChange()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A toggle that reveals a date picker; off means no day.
struct OptionalDayPicker: View {
    let title: String
    @Binding var day: Day?
    var identifier: String

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { day != nil },
            set: { day = $0 ? (day ?? .today()) : nil }
        ))
        .accessibilityIdentifier(identifier)
        if let current = day {
            HStack {
                DatePicker(
                    title,
                    selection: Binding(
                        get: { current.date() },
                        set: { day = Day($0) }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
                Spacer()
                Button("Today") { day = .today() }
                Button("Tomorrow") { day = Day.today().adding(days: 1) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}
