import SwiftUI

/// Keyboard shortcut commands for iPad external keyboards and macOS.
///
/// Applied via `.commands { BregaCommands() }` on the WindowGroup scene.
/// Routes actions through `FocusedValues` to the active window's state.
struct BregaCommands: Commands {
    @FocusedValue(\.quickAddAction) private var quickAdd
    @FocusedValue(\.sidebarItem) private var sidebarItem
    @FocusedValue(\.completeTaskAction) private var completeTask
    @FocusedValue(\.toggleTimerAction) private var toggleTimer
    @FocusedValue(\.startFocusAction) private var startFocus

    var body: some Commands {
        // Task commands
        CommandGroup(after: .newItem) {
            Button("New Task") {
                quickAdd?()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(quickAdd == nil)
        }

        // View switching — ⌘1 through ⌘6
        CommandMenu("Views") {
            ForEach(Array(SidebarItem.views.enumerated()), id: \.element) { index, item in
                Button(item.title) {
                    sidebarItem?.wrappedValue = item
                }
                .keyboardShortcut(
                    KeyEquivalent(Character(String(index + 1))),
                    modifiers: .command
                )
            }

            Divider()

            Button("Habits") {
                sidebarItem?.wrappedValue = .habits
            }
            .keyboardShortcut("5", modifiers: .command)

            Button("Timer") {
                sidebarItem?.wrappedValue = .timer
            }
            .keyboardShortcut("6", modifiers: .command)

            Button("Weekly Review") {
                sidebarItem?.wrappedValue = .review
            }
            .keyboardShortcut("7", modifiers: .command)
        }

        // Task actions
        CommandMenu("Task") {
            Button("Mark Done") {
                completeTask?()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(completeTask == nil)

            Divider()

            Button("Start/Stop Timer") {
                toggleTimer?()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(toggleTimer == nil)

            Button("Start Focus Session") {
                startFocus?()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(startFocus == nil)
        }
    }
}
