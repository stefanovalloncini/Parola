import Foundation
import ParolaCore

/// Trim Audio open on an entry, with the lines it was opened to cut.
struct TrimSheetRequest: Identifiable, Equatable {
    let id = UUID()
    let entryID: LibraryEntry.ID
    var lines: Set<TranscriptSegment.ID> = []
}

extension AppModel {
    /// Trim Audio… from the menus: says why when it can't run.
    func openTrimSheet(for id: LibraryEntry.ID, cuttingLines lines: Set<TranscriptSegment.ID> = []) {
        if let reason = trimBlocker(for: id) {
            warn(reason, title: .notTrimmed)
            return
        }
        playback.pauseIfPlaying()
        entryTrims.sheet = TrimSheetRequest(entryID: id, lines: lines)
    }

    func openTrimSheetForSelection(cuttingLines lines: Set<TranscriptSegment.ID>) {
        guard let id = selectedEntryID else { return }
        openTrimSheet(for: id, cuttingLines: lines)
    }

    /// Why no cut could trim the recording, from its files alone, or nil: the sheet asks as it opens, so the reason
    /// comes before any cut is drawn. Reasons that depend on the cuts or on the moment wait for Trim.
    func trimSheetRefusal(for id: LibraryEntry.ID) async -> String? {
        do {
            try await library.checkTrim(id)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return Self.trimFailure(error)
        }
    }

    func closeTrimSheet() {
        guard let request = entryTrims.sheet else { return }
        cancelTrim(of: request.entryID)
        entryTrims.sheet = nil
    }

    /// While the original is in Recently Deleted: the day of the trim and the last day the original is kept.
    func trimmedLine(for id: LibraryEntry.ID) -> (trimmedOn: Date, keptUntil: Date)? {
        guard let stamp = libraryEntry(id: id)?.trimmed, let original = originalCopy(of: id),
              let deletedAt = original.deletedAt else { return nil }
        return (stamp.at, RecentlyDeletedCopy.deadline(deletedAt: deletedAt, retentionDays: Self.trashRetentionDays))
    }

    nonisolated static func trimmedLineText(trimmedOn: Date, keptUntil: Date, bundle: Bundle = .main) -> String {
        String(
            localized: "Trimmed on \(AppFormat.dayAndMonth(trimmedOn)). The original is in Recently Deleted until \(AppFormat.dayAndMonth(keptUntil)).",
            bundle: bundle
        )
    }

    nonisolated static func restoreOriginalTitle(bundle: Bundle = .main) -> String {
        String(localized: "Restore the original recording?", bundle: bundle)
    }

    nonisolated static func restoreOriginalMessage(title: String, bundle: Bundle = .main) -> String {
        String(
            localized: "“\(title)” goes back to how it was before you trimmed it. The trimmed version moves to Recently Deleted.",
            bundle: bundle
        )
    }
}
