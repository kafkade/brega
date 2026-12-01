import Foundation

/// What the task editor sheet is for.
enum TaskEditorRequest: Identifiable, Equatable {
    case new(TaskDraft)
    case edit(TaskItem)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let task): task.id
        }
    }
}
