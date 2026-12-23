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
        guard let values = volumeValues(of: folder), let free = freeBytes(in: values), free > 0 else { return nil }
        return DiskSpace(freeBytes: free, volumeName: values.volumeLocalizedName ?? "")
    }

    /// The bytes free now on the disk that holds `folder`, purgeable caches counted; 0 on a full disk, nil when it can't be read.
    public static func freeBytes(at folder: URL) -> Int64? {
        volumeValues(of: folder).flatMap(freeBytes(in:))
    }

    // A URL keeps the values once read from it, off the main thread for good, so each reading asks a URL of its own.
    private static func volumeValues(of folder: URL) -> URLResourceValues? {
        try? URL(fileURLWithPath: folder.path).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeLocalizedNameKey,
        ])
    }

    private static func freeBytes(in values: URLResourceValues) -> Int64? {
        usable(important: values.volumeAvailableCapacityForImportantUsage, plain: values.volumeAvailableCapacity.map(Int64.init))
    }

    /// macOS answers 0 for the figure with purgeable space on disks other than the startup one, where the plain one counts.
    static func usable(important: Int64?, plain: Int64?) -> Int64? {
        guard let important, important > 0 else { return plain }
        return important
    }

    /// What `--test-free-space` stands in for the reading with.
    public static func fixed(_ freeBytes: Int64, volumeName: String = "Macintosh HD") -> @Sendable (URL) -> DiskSpace? {
        { _ in DiskSpace(freeBytes: freeBytes, volumeName: volumeName) }
    }
}
