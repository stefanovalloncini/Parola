import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    // MARK: - The main window's Find, kept under the names the app and its tests know

    var findIsOpen: Bool {
        get { find.isOpen }
        set { find.isOpen = newValue }
    }

    var findQuery: String {
        get { find.query }
        set { find.query = newValue }
    }

    var findCaseSensitive: Bool {
        get { find.caseSensitive }
        set { find.caseSensitive = newValue }
    }

    var findWholeWords: Bool {
        get { find.wholeWords }
        set { find.wholeWords = newValue }
    }

    var findReplacement: String {
        get { find.replacement }
        set { find.replacement = newValue }
    }

    var matches: [TranscriptMatch] { find.matches }

    var currentMatchIndex: Int {
        get { find.currentMatchIndex }
        set { find.currentMatchIndex = newValue }
    }

    var currentMatch: TranscriptMatch? { find.currentMatch }

    var hasMatches: Bool { find.hasMatches }

    /// Counts Edit › Find…; the find bar watches it, so a second ⌘F puts the caret back too.
    var findFocusRequests: Int { find.focusRequests }

    /// Counts every replacement, so the find bar lets go of its field and the next ⌘Z reaches the transcript.
    var findReplacements: Int { find.replacementCount }

    func match(in segmentID: TranscriptSegment.ID) -> [TranscriptMatch] { find.matches(in: segmentID) }

    func goToNextMatch() { find.next() }

    func goToPreviousMatch() { find.previous() }

    func scheduleRecomputeMatches() { find.scheduleRescan(startingOver: false) }

    func recomputeMatches() { find.rescanNow() }

    // MARK: - What only the main window does with Find

    /// The index matches tokens, not substrings, so the jump stands alone and Find opens only on a query a segment holds.
    func revealInTranscript(_ query: String, at firstHit: LibrarySearchIndex.Match.FirstHit? = nil) {
        guard let transcript else { return }
        if let firstHit, let id = Self.revealTarget(for: firstHit, in: transcript.segments) {
            currentSegmentID = id
            pendingRevealSegmentID = id
        }
        guard Self.transcriptHasMatch(query, caseSensitive: findCaseSensitive, wholeWords: findWholeWords, in: transcript.segments) else { return }
        find.open()
        // The 150 ms rescan this starts re-selects the first Find match.
        if findQuery == query { find.scheduleRescan(startingOver: true) } else { findQuery = query }
    }

    /// Stops at the first hit instead of collecting every one, so a Find-closed jump doesn't rescan the whole transcript twice.
    static func transcriptHasMatch(_ query: String, caseSensitive: Bool, wholeWords: Bool = false, in segments: [TranscriptSegment]) -> Bool {
        Transcript.containsMatch(query, caseSensitive: caseSensitive, wholeWords: wholeWords, in: segments)
    }

    /// The index quantizes a boundary to hundredths, so a segment can start a few milliseconds past the time the row shows.
    private static let revealTimeTolerance = 0.005

    /// The row shows the hit's time, so the time picks the segment. `segmentIndex` is a position in
    /// an array the index built rather than the one `load` handed the app, so it stands only where
    /// its segment carries that time; a hit past the end of the transcript picks nothing at all.
    static func revealTarget(
        for hit: LibrarySearchIndex.Match.FirstHit,
        in segments: [TranscriptSegment]
    ) -> TranscriptSegment.ID? {
        if segments.indices.contains(hit.segmentIndex),
           abs(segments[hit.segmentIndex].start - hit.seconds) <= revealTimeTolerance {
            return segments[hit.segmentIndex].id
        }
        guard let last = segments.last, hit.seconds <= last.end + revealTimeTolerance else { return nil }
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start <= hit.seconds + revealTimeTolerance { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? segments[low - 1].id : nil
    }

    func replaceCurrentMatch() {
        guard let transcript, let match = find.currentMatch else { return }
        applyTranscriptEdit(
            transcript.applying(replacement: findReplacement, to: match),
            actionName: String(localized: "Replace")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }

    func replaceAllMatches() {
        guard let transcript, !findQuery.isEmpty else { return }
        applyTranscriptEdit(
            transcript.replacingAll(findQuery, with: findReplacement, caseSensitive: findCaseSensitive, wholeWords: findWholeWords),
            actionName: String(localized: "Replace All")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }
}
