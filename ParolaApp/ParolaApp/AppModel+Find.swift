import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    // MARK: - What only the main window does with Find

    /// The index matches tokens, not substrings, so the jump stands alone and Find opens only on a query a segment holds.
    func revealInTranscript(_ query: String, at firstHit: LibrarySearchIndex.Match.FirstHit? = nil) {
        let target = firstHit.map { FindTarget(query: query, segmentIndex: $0.segmentIndex, seconds: $0.seconds) }
        reveal(query, at: target)
    }

    /// Scrolls to the target's segment and starts Find on the match there, not the first one.
    func revealInTranscript(_ target: FindTarget) {
        reveal(target.query, at: target)
    }

    private func reveal(_ query: String, at target: FindTarget?) {
        guard let transcript else { return }
        if let target, let id = target.segmentID(in: transcript.segments) {
            currentSegmentID = id
            pendingRevealSegmentID = id
        }
        guard Self.transcriptHasMatch(query, caseSensitive: find.caseSensitive, wholeWords: find.wholeWords, in: transcript.segments) else { return }
        if let target {
            find.open(at: target)
            return
        }
        find.open()
        // The 150 ms rescan this starts re-selects the first Find match.
        if find.query == query { find.scheduleRescan(startingOver: true) } else { find.query = query }
    }

    /// Stops at the first hit instead of collecting every one, so a Find-closed jump doesn't rescan the whole transcript twice.
    static func transcriptHasMatch(_ query: String, caseSensitive: Bool, wholeWords: Bool = false, in segments: [TranscriptSegment]) -> Bool {
        Transcript.containsMatch(query, caseSensitive: caseSensitive, wholeWords: wholeWords, foldingAccents: !caseSensitive, in: segments)
    }

    static func revealTarget(
        for hit: LibrarySearchIndex.Match.FirstHit,
        in segments: [TranscriptSegment]
    ) -> TranscriptSegment.ID? {
        FindTarget.segmentID(segmentIndex: hit.segmentIndex, seconds: hit.seconds, in: segments)
    }

    func replaceCurrentMatch() {
        guard let transcript, let match = find.currentMatch else { return }
        applyTranscriptEdit(
            transcript.applying(replacement: find.replacement, to: match).droppingTranslations(ofLinesChangedFrom: transcript),
            actionName: String(localized: "Replace")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }

    func replaceAllMatches() {
        guard let transcript, !find.query.isEmpty else { return }
        applyTranscriptEdit(
            transcript.replacingAll(
                find.query, with: find.replacement,
                caseSensitive: find.caseSensitive, wholeWords: find.wholeWords, foldingAccents: !find.caseSensitive
            ).droppingTranslations(ofLinesChangedFrom: transcript),
            actionName: String(localized: "Replace All")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }
}
