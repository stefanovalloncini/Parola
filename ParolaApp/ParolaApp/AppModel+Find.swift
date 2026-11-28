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
        guard Self.transcriptHasMatch(query, caseSensitive: findCaseSensitive, wholeWords: findWholeWords, in: transcript.segments) else { return }
        if let target {
            find.open(at: target)
            return
        }
        find.open()
        // The 150 ms rescan this starts re-selects the first Find match.
        if findQuery == query { find.scheduleRescan(startingOver: true) } else { findQuery = query }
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
            transcript.applying(replacement: findReplacement, to: match).droppingTranslations(ofLinesChangedFrom: transcript),
            actionName: String(localized: "Replace")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }

    func replaceAllMatches() {
        guard let transcript, !findQuery.isEmpty else { return }
        applyTranscriptEdit(
            transcript.replacingAll(
                findQuery, with: findReplacement,
                caseSensitive: findCaseSensitive, wholeWords: findWholeWords, foldingAccents: !findCaseSensitive
            ).droppingTranslations(ofLinesChangedFrom: transcript),
            actionName: String(localized: "Replace All")
        )
        find.rescanNow(selecting: true)
        find.noteReplacement()
    }
}
