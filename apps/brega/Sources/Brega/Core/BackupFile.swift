import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// An encrypted brega backup (`.bregabak`).
    static let bregaBackup = UTType(filenameExtension: "bregabak", conformingTo: .data) ?? .data
}

/// An encrypted backup to save with the system file exporter (e.g. to
/// Files or iCloud Drive). The bytes are already encrypted by the core.
struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.bregaBackup, .data]

    let data: Data

    init(url: URL) throws {
        data = try Data(contentsOf: url)
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
