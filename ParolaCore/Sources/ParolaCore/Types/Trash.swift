import Foundation
import os

public enum Trash {
    private static let testFolder = OSAllocatedUnfairLock<URL?>(initialState: nil)

    /// Test seam: the system Trash ignores a sandboxed home and lands in the real one, so a test or a sandbox names a folder of its own.
    public static func useFolder(_ folder: URL?) {
        testFolder.withLock { $0 = folder }
    }

    /// Moves `item` to the system Trash, or into the test folder when one is set; returns where it went.
    @discardableResult
    public static func move(_ item: URL, into folder: URL? = nil) throws -> URL? {
        guard let folder = folder ?? testFolder.withLock({ $0 }) else {
            var trashed: NSURL?
            try FileManager.default.trashItem(at: item, resultingItemURL: &trashed)
            return trashed as URL?
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var destination = folder.appendingPathComponent(item.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("\(UUID().uuidString)-\(item.lastPathComponent)")
        }
        try FileManager.default.moveItem(at: item, to: destination)
        return destination
    }
}
