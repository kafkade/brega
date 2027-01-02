import BregaSwift

/// Why this device's library, or an earlier build's vault, can't be opened
/// (contracts/ffi-library.md). Each has one message; none changes anything.
enum LibraryRefusal: String, Equatable, Sendable, CaseIterable {
    case wrongKey
    case damaged
    case wrongKeyOrDamaged
    case notEncrypted
    case newerVersion
    case earlierBuild
    case busy
    case cantWrite

    init(_ reason: BregaRefusal) {
        switch reason {
        case .wrongKey: self = .wrongKey
        case .damaged: self = .damaged
        case .wrongKeyOrDamaged: self = .wrongKeyOrDamaged
        case .notEncrypted: self = .notEncrypted
        case .newerVersion: self = .newerVersion
        case .earlierBuild: self = .earlierBuild
        case .busy: self = .busy
        case .cantWrite: self = .cantWrite
        }
    }

    var message: String {
        switch self {
        case .wrongKey: "This device's key doesn't open your library."
        case .damaged: "Your library is damaged and can't be opened."
        case .wrongKeyOrDamaged: "Your library can't be opened: the key doesn't fit, or the library is damaged."
        case .notEncrypted: "These files aren't an encrypted brega library."
        case .newerVersion: "Your library was made by a newer version of brega. Update brega to open it."
        case .earlierBuild: "This vault was made by an earlier test build and can't be opened."
        case .busy: "brega is still using your library. Try again in a moment."
        case .cantWrite: "brega can't write to your library's folder."
        }
    }

    /// Said after every refusal but `busy`, which passes on its own.
    var keptNote: String? {
        switch self {
        case .busy: nil
        case .earlierBuild: "Erase it to start over; you can bring your data back from iCloud or a backup."
        default: "Your library and its key are kept. You can try again, or erase this device's library and bring your data back from iCloud or a backup."
        }
    }
}
