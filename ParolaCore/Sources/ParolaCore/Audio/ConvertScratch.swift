import Foundation

/// The folder each converted or copied file for a run lives in, and the one kind of folder its clean-up may delete.
enum ConvertScratch {
    static let prefix = "parola-convert-"

    static func make() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Deletes the folder holding `file` only when it is one `make()` made; any other folder is left alone.
    static func discard(holding file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(prefix) else {
            ParolaLog.notice(.models, "a copy outside a scratch folder was left in place")
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
