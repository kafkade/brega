import SwiftUI

/// The Mac sidebar: task views, areas, then Habits, Timer, Weekly Review,
/// and Settings.
///
/// Drop tasks on Today to plan them for today, or on an area to move them.
struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @Binding var selection: SidebarItem

    @State private var areas: [AreaItem] = []
    @State private var editor: AreaEditorRequest?
    @State private var pendingArchive: AreaItem?

    // List(selection:) needs an optional binding.
    private var optionalSelection: Binding<SidebarItem?> {
        Binding<SidebarItem?>(
            get: { selection },
            set: { if let newValue = $0 { selection = newValue } }
        )
    }

    var body: some View {
        List(selection: optionalSelection) {
            Section("Views") {
                ForEach(SidebarItem.views, id: \.self) { item in
                    Label(item.title, systemImage: item.icon)
                        .tag(item)
                        .dropDestination(for: TaskTransferable.self) { items, _ in
                            drop(items, on: item)
                        }
                }
            }

            Section {
                ForEach(areas) { area in
                    AreaLabel(area: area)
                        .tag(SidebarItem.area(id: area.id))
                        .dropDestination(for: TaskTransferable.self) { items, _ in
                            drop(items, on: .area(id: area.id))
                        }
                        .contextMenu { AreaMenu(area: area, editor: $editor, pendingArchive: $pendingArchive) }
                }
            } header: {
                HStack {
                    Text("Areas")
                    Spacer()
                    Button { editor = .new } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("New Area")
                        .accessibilityLabel("New Area")
                        .accessibilityIdentifier("newArea")
                }
            }

            Section {
                Label(SidebarItem.habits.title, systemImage: SidebarItem.habits.icon).tag(SidebarItem.habits)
                Label(SidebarItem.timer.title, systemImage: SidebarItem.timer.icon).tag(SidebarItem.timer)
                Label(SidebarItem.review.title, systemImage: SidebarItem.review.icon)
                    .tag(SidebarItem.review)
                    .accessibilityIdentifier("sidebarReview")
            }

            Section {
                Label(SidebarItem.settings.title, systemImage: SidebarItem.settings.icon).tag(SidebarItem.settings)
            }
        }
        .navigationTitle("brega")
        .sheet(item: $editor) { AreaEditorView(request: $0) }
        .archiveAreaDialog($pendingArchive)
        .task(id: appState.dataVersion) {
            areas = (try? await appState.client.listAreas()) ?? []
            if case .area(let id) = selection, !areas.contains(where: { $0.id == id }) {
                selection = .today
            }
        }
    }

    private func drop(_ items: [TaskTransferable], on target: SidebarItem) -> Bool {
        let ids = items.map(\.taskId)
        let client = appState.client
        switch target {
        case .today:
            run { for id in ids { _ = try await client.planTask(id: id, day: .today()) } }
        case .area(let areaId):
            run { for id in ids { _ = try await client.assignTask(id: id, areaId: areaId) } }
        default:
            return false
        }
        return !ids.isEmpty
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch {
                appState.actionError = error.localizedDescription
            }
            appState.dataDidChange()
        }
    }
}
