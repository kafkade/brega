import SwiftUI

/// What the area editor sheet is for.
enum AreaEditorRequest: Identifiable {
    case new
    case edit(AreaItem)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let area): area.id
        }
    }
}

/// Create or edit an area: name and optional weekly budget.
struct AreaEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let request: AreaEditorRequest

    @State private var name = ""
    @State private var budgetText = ""
    @State private var error: String?
    @State private var isSaving = false
    @SwiftUI.FocusState private var nameFocused: Bool

    private var isNew: Bool { if case .new = request { true } else { false } }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Work, Home, Health"))
                    .focused($nameFocused)
                    .accessibilityIdentifier("areaName")
                Section {
                    LabeledContent("Weekly budget") {
                        TextField("Weekly budget", text: $budgetText, prompt: Text("e.g. 10h"))
                            .multilineTextAlignment(.trailing)
                            .labelsHidden()
                            .platformTextInputAutocapitalizationNever()
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("areaBudgetInput")
                    }
                    if let message = budgetError {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(BregaTheme.Colors.destructive)
                    }
                } footer: {
                    Text("How much time you want to spend on this area each week. Leave empty for no budget.")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(BregaTheme.Colors.destructive)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New Area" : "Edit Area")
            .platformInlineNavigationBarTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") { Task { await save() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("saveArea")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 260)
        #endif
        .onAppear {
            if case .edit(let area) = request {
                name = area.name
                budgetText = area.weeklyBudgetMinutes.map(DurationText.format) ?? ""
            }
            nameFocused = true
        }
    }

    private var trimmedBudget: String { budgetText.trimmingCharacters(in: .whitespaces) }

    private var budgetError: String? {
        guard !trimmedBudget.isEmpty else { return nil }
        if case .failure(let e) = DurationText.parse(trimmedBudget) { return e.message }
        return nil
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && budgetError == nil && !isSaving
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }
        let budget = trimmedBudget.isEmpty ? nil : try? DurationText.parse(trimmedBudget).get()
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        do {
            switch request {
            case .new:
                _ = try await appState.client.addArea(name: trimmedName, weeklyBudgetMinutes: budget)
            case .edit(let area):
                _ = try await appState.client.updateArea(id: area.id, name: trimmedName, weeklyBudgetMinutes: budget)
            }
            appState.dataDidChange()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The iPhone Lists tab: Upcoming, Logbook, and each area with its budget.
struct AreasView: View {
    @Environment(AppState.self) private var appState

    @State private var areas: [AreaItem] = []
    @State private var editor: AreaEditorRequest?
    @State private var pendingArchive: AreaItem?

    var body: some View {
        List {
            Section {
                ForEach([SidebarItem.upcoming, .logbook, .review], id: \.self) { item in
                    NavigationLink(value: item) {
                        Label(item.title, systemImage: item.icon)
                    }
                    .accessibilityIdentifier("list-\(item.title)")
                }
            }
            Section("Areas") {
            ForEach(areas) { area in
                NavigationLink(value: SidebarItem.area(id: area.id)) {
                    AreaLabel(area: area)
                }
                .contextMenu { AreaMenu(area: area, editor: $editor, pendingArchive: $pendingArchive) }
                .swipeActions {
                    Button("Archive") { pendingArchive = area }.tint(.orange)
                    Button("Edit") { editor = .edit(area) }
                }
            }
            if areas.isEmpty {
                Text("Areas group tasks by the roles in your life, like Work or Home.")
                    .foregroundStyle(.secondary)
            }
            }
        }
        .navigationTitle("Lists")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editor = .new } label: { Label("New Area", systemImage: "plus") }
                    .accessibilityIdentifier("newArea")
            }
        }
        .sheet(item: $editor) { AreaEditorView(request: $0) }
        .archiveAreaDialog($pendingArchive)
        .task(id: appState.dataVersion) {
            areas = (try? await appState.client.listAreas()) ?? []
        }
    }
}

/// An area's name and budget.
struct AreaLabel: View {
    let area: AreaItem

    var body: some View {
        HStack {
            Label(area.name, systemImage: "square.stack")
            Spacer()
            if let budget = area.weeklyBudgetMinutes {
                Text("\(DurationText.format(budget))/wk")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityIdentifier("area-\(area.name)")
    }
}

/// Edit and archive actions for an area.
struct AreaMenu: View {
    let area: AreaItem
    @Binding var editor: AreaEditorRequest?
    @Binding var pendingArchive: AreaItem?

    var body: some View {
        Button("Edit…") { editor = .edit(area) }
        Button("Archive…") { pendingArchive = area }
    }
}

extension View {
    /// Confirm archiving an area.
    func archiveAreaDialog(_ area: Binding<AreaItem?>, onArchived: @escaping () -> Void = {}) -> some View {
        modifier(ArchiveAreaDialog(area: area, onArchived: onArchived))
    }
}

private struct ArchiveAreaDialog: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var area: AreaItem?
    let onArchived: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Archive “\(area?.name ?? "")”?",
            isPresented: Binding(get: { area != nil }, set: { if !$0 { area = nil } }),
            titleVisibility: .visible
        ) {
            Button("Archive") {
                guard let target = area else { return }
                Task {
                    do {
                        try await appState.client.archiveArea(id: target.id)
                        onArchived()
                    } catch {
                        appState.actionError = error.localizedDescription
                    }
                    appState.dataDidChange()
                }
            }
        } message: {
            Text("It leaves your lists; its unplanned open tasks show in the Inbox. Its tasks keep the area, so its history stays in the Weekly Review.")
        }
    }
}
