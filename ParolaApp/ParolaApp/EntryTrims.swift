import Foundation
import os
import ParolaCore

/// The trims and restores running now, by entry, and what the app keeps around them.
struct EntryTrims {
    struct Running {
        let stop: AudioTrim.Stop
        var progress: Double
        var started = Date()
    }

    var running: [LibraryEntry.ID: Running] = [:]
    /// The content each entry held when a trim or a restore of it started, until the content it swapped in is on screen.
    var swapping: [LibraryEntry.ID: ContentStamp] = [:]
    /// Moves with every trim or restore that lands, so a view showing an entry's old content lets it go.
    var swaps = 0
    /// The launch's settling of trims a quit or a crash cut short; the sweeps that read the library wait for it.
    var settling: Task<Void, Never>?
    var restoreAsk: OriginalRestoreAsk?
    var sheet: TrimSheetRequest?
    /// The free space on the volume of a folder; a test stands in for the disk.
    var freeSpace: @Sendable (URL) -> Int64? = { AppModel.freeSpace(at: $0) }

    func isTrimming(_ id: LibraryEntry.ID) -> Bool {
        running[id] != nil
    }

    func isSwapping(_ id: LibraryEntry.ID) -> Bool {
        swapping[id] != nil
    }

    /// A trim or a restore of the entry is under way: its transcript and audio are about to change.
    func isBusy(_ id: LibraryEntry.ID) -> Bool {
        running[id] != nil || swapping[id] != nil
    }

    var busyIDs: Set<LibraryEntry.ID> {
        Set(running.keys).union(swapping.keys)
    }
}

/// Lets a trim's progress through once it moved at least a percent since the last one let through, and the end once.
final class TrimProgressGate: Sendable {
    private let last = OSAllocatedUnfairLock(initialState: 0.0)

    func passes(_ fraction: Double) -> Bool {
        last.withLock { last in
            guard fraction - last >= 0.01 || (fraction >= 1 && last < 1) else { return false }
            last = fraction
            return true
        }
    }
}

/// Why a trim or a restore did not happen, in words for the person who asked.
struct TrimNotDone: LocalizedError, Equatable {
    let reason: String

    var errorDescription: String? { reason }
}
