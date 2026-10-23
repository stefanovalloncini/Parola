import Foundation

/// Room left on the volume that holds the models folder.
public struct DiskSpace: Sendable, Equatable {
    public let freeBytes: Int64
    public let volumeName: String

    public init(freeBytes: Int64, volumeName: String) {
        self.freeBytes = freeBytes
        self.volumeName = volumeName
    }

    /// Counts what macOS can free on its own (purgeable caches), as Finder does. Nil when the volume can't be read.
    public static func reading(_ folder: URL) -> DiskSpace? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeLocalizedNameKey,
        ]
        guard let values = try? folder.resourceValues(forKeys: keys) else { return nil }
        let plain = values.volumeAvailableCapacity.map(Int64.init)
        guard let free = [values.volumeAvailableCapacityForImportantUsage, plain].lazy.compactMap({ $0 }).first(where: { $0 > 0 })
        else { return nil }
        return DiskSpace(freeBytes: free, volumeName: values.volumeLocalizedName ?? "")
    }

    /// What `--test-free-space` stands in for the reading with.
    public static func fixed(_ freeBytes: Int64, volumeName: String = "Macintosh HD") -> @Sendable (URL) -> DiskSpace? {
        { _ in DiskSpace(freeBytes: freeBytes, volumeName: volumeName) }
    }
}
