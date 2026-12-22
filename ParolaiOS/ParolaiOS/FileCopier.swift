import Foundation

enum FileCopier {
    /// On a copy until it is whole, so one that a kill cut short is never taken for the file.
    static let partialExtension = "partial"

    static func copy(from source: URL, to destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let partial = destination.appendingPathExtension(partialExtension)
            try FileManager.default.copyItem(at: source, to: partial)
            try FileManager.default.moveItem(at: partial, to: destination)
        }.value
    }
}
