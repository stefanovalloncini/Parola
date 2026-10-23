import Foundation
import ParolaCore

/// Files a drag handed over after the drop (Photos, Voice Memos), each in a folder of its own so its promised name stays as it is.
enum ReceivedFiles {
    static let folderName = "received"
    static let keepFor: TimeInterval = 7 * 24 * 60 * 60

    static func newFolder(under scratch: URL = RecordingScratch.directory) throws -> URL {
        let folder = scratch
            .appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated static func sweep(under scratch: URL = RecordingScratch.directory, now: Date = Date()) {
        let root = scratch.appendingPathComponent(folderName, isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for folder in folders {
            guard let modified = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > keepFor else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
