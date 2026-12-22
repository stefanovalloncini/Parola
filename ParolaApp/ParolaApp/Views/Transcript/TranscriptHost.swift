import SwiftUI
import ParolaCore

/// Which transcript a view draws: the main window's open entry, the run it is waiting for, or a viewer's own.
@MainActor
enum TranscriptHost {
    case main(AppModel)
    case run(AppModel)
    case viewer(EntryWindowSession)

    var playback: TranscriptPlayback {
        switch self {
        case .main(let model), .run(let model): model.playback
        case .viewer(let session): session.playback
        }
    }

    var find: TranscriptFinder {
        switch self {
        case .main(let model), .run(let model): model.find
        case .viewer(let session): session.find
        }
    }

    var entryID: LibraryEntry.ID? {
        switch self {
        case .main(let model): model.selectedEntryID
        case .run: nil
        case .viewer(let session): session.entryID
        }
    }

    var transcript: Transcript? {
        switch self {
        case .main(let model): model.transcript
        case .run(let model): model.liveRun.transcript
        case .viewer(let session): session.transcript
        }
    }

    /// Moves when the transcript changes: the main window's counter, or the viewer's count of loads.
    var version: Int {
        switch self {
        case .main(let model): model.transcriptVersion
        // Never the main window's own count, or the finished text could go unnoticed when the two agree.
        case .run(let model): -1 - model.liveRun.version
        case .viewer(let session): session.transcriptVersion
        }
    }

    var speakers: [String] {
        switch self {
        case .main(let model): model.peopleController.transcriptSpeakers
        case .run: []
        case .viewer(let session): session.speakers
        }
    }

    var favorites: Set<Int> {
        switch self {
        case .main(let model): model.selectedEntryFavorites
        case .run: []
        case .viewer(let session): session.favorites
        }
    }

    /// The chapter list headings and the scrubber read; the main window's is the edited one.
    var chapters: [Chapter] {
        switch self {
        case .main(let model): model.smartChapters
        case .run: []
        case .viewer(let session): session.transcript?.chapterList ?? []
        }
    }

    var flags: [EntryFlag] {
        switch self {
        case .main(let model): model.selectedEntryFlags
        case .run: []
        case .viewer(let session): session.flags
        }
    }

    func note(for segmentID: TranscriptSegment.ID) -> String? {
        switch self {
        case .main(let model): model.currentSegmentNote(for: segmentID)
        case .run: nil
        case .viewer(let session): session.notes[String(segmentID)]
        }
    }

    /// The colour index each assigned speaker label wears, resolved through the people directory when read.
    var speakerColorIndices: [String: Int] {
        switch self {
        case .main(let model): model.peopleController.speakerColorIndices
        case .run: [:]
        case .viewer(let session): session.speakerColorIndices
        }
    }

    func speakerColor(for label: String) -> Color {
        switch self {
        case .main(let model): model.peopleController.speakerColor(for: label)
        case .run: DS.speakerColor(for: label, colorIndex: nil)
        case .viewer(let session): DS.speakerColor(for: label, colorIndex: session.speakerColorIndices[label])
        }
    }

    /// Speakers with no person and a label the detection made, the ones Jump to Next Unnamed Speaker visits.
    var unnamedSpeakers: [String] {
        speakers.filter { !hasPerson(forSpeaker: $0) && AppModel.isDetectedSpeakerLabel($0) }
    }

    func hasPerson(forSpeaker label: String) -> Bool {
        switch self {
        case .main(let model): model.peopleController.person(forSpeaker: label) != nil
        case .run: false
        case .viewer(let session): session.colorIndex(forSpeaker: label) != nil
        }
    }

    /// A filter set in the main pane belongs to that pane, so a viewer never shows favourites only.
    var favoritesOnly: Bool {
        switch self {
        case .main(let model): model.favoritesOnly
        case .run, .viewer: false
        }
    }

    /// Nil once the speakers it picks are gone, whichever page renamed them.
    var speakerFilter: SpeakerFilter? {
        get {
            let picked: SpeakerFilter? = switch self {
            case .main(let model): model.selectedEntryID.flatMap { model.entrySpeakerFilters[$0] }
            case .run: nil
            case .viewer(let session): session.speakerFilter
            }
            return picked.flatMap { SpeakerFilter.kept($0, speakers: speakers, unnamed: unnamedSpeakers) }
        }
        nonmutating set {
            switch self {
            case .main(let model):
                guard let entryID = model.selectedEntryID else { return }
                if let newValue {
                    model.entrySpeakerFilters[entryID] = newValue
                } else {
                    model.entrySpeakerFilters.removeValue(forKey: entryID)
                }
            case .run:
                break
            case .viewer(let session):
                session.speakerFilter = newValue
            }
        }
    }

    /// The speakers the filter chips keep while the cards they narrow are on screen; nil when no filter is in effect.
    func filteredSpeakers(displayMode: TranscriptDisplayMode) -> Set<String>? {
        guard displayMode == .segments, let filter = speakerFilter else { return nil }
        if case .main(let model) = self, model.transcriptPaneMode != .transcript { return nil }
        return filter.shownSpeakers(unnamed: unnamedSpeakers)
    }

    /// Whether the window changes the document; the one switch for hover controls, the assign button and every editing action.
    var isEditable: Bool {
        if case .main = self { return true }
        return false
    }

    /// The reading's key: set for the one window the Read Aloud highlight, follow and pill belong to.
    var readingKey: String? {
        switch self {
        case .main(let model): model.readingViewKey
        case .run, .viewer: nil
        }
    }

    /// A line of a run that has only just come in.
    func isFresh(_ id: TranscriptSegment.ID) -> Bool {
        if case .run(let model) = self { return model.liveRun.isFresh(id) }
        return false
    }

    /// Another entry opens at its top, unless a search hit or an Open from Now Reading is about to place it.
    var startsAtTop: Bool {
        guard playback.pendingRevealSegmentID == nil else { return false }
        switch self {
        case .main(let model): return !model.readAloud.revealPending
        case .run: return false
        case .viewer: return true
        }
    }

    var showsTitleHeading: Bool {
        if case .viewer = self { return false }
        return true
    }

    /// The text is still coming in.
    var isRunning: Bool {
        if case .run = self { return true }
        return false
    }

    var pendingEditSegmentID: TranscriptSegment.ID? {
        switch self {
        case .main(let model): model.pendingSegmentEditID
        case .run, .viewer: nil
        }
    }

    func requestEditHint() {
        if case .viewer(let session) = self { session.requestEditHint() }
    }

    /// A scroll the app didn't make itself ends the reading's follow; a viewer's scroll never reaches the reading.
    func readingScrolledByUser() {
        if case .main(let model) = self { model.readingScrolledByUser() }
    }

    /// Where a layout leaving for the Summary or Chat pane keeps its rows; nil while it leaves for anything else.
    var rowsKeptForPaneSwitch: KeptTranscriptRows? {
        guard case .main(let model) = self, model.transcriptPaneMode != .transcript else { return nil }
        return model.keptTranscriptRows
    }

    var keptRows: KeptTranscriptRows? {
        if case .main(let model) = self { model.keptTranscriptRows } else { nil }
    }
}

extension View {
    /// Runs `action` once another transcript takes the place of the main window's; a save that only gives it an entry isn't that.
    func onTranscriptReplaced(perform action: @escaping () -> Void) -> some View {
        modifier(TranscriptReplacedAction(action: action))
    }
}

private struct TranscriptReplacedAction: ViewModifier {
    let action: () -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.onChange(of: model.openTranscriptID) { left, _ in
            if !model.isStillOpen(left) { action() }
        }
    }
}

/// A long transcript builds its rows off the main actor; kept across Summary or Chat, the switch back draws them at once.
@MainActor
final class KeptTranscriptRows {
    private var kept: (matches: (Any) -> Bool, rows: Any)?

    func keep<Key: Equatable, Rows>(_ rows: Rows, for key: Key) {
        kept = ({ ($0 as? Key) == key }, rows)
    }

    /// The rows kept for `key`, once.
    func take<Key: Equatable, Rows>(_: Rows.Type, for key: Key) -> Rows? {
        defer { kept = nil }
        guard let kept, kept.matches(key) else { return nil }
        return kept.rows as? Rows
    }

    func clear() {
        kept = nil
    }
}

/// The wait both layouts make for the row or chunk a search result named: it exists only once the derive or the build lands.
@MainActor
enum PendingReveal {
    static func waitUntil(_ isReady: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(60)
        repeat {
            try? await Task.sleep(for: .milliseconds(16))
        } while !isReady() && !Task.isCancelled && ContinuousClock.now < deadline
        return isReady()
    }
}

extension TranscriptHost: Equatable {
    nonisolated static func == (lhs: TranscriptHost, rhs: TranscriptHost) -> Bool {
        switch (lhs, rhs) {
        case let (.main(a), .main(b)), let (.run(a), .run(b)): a === b
        case let (.viewer(a), .viewer(b)): a === b
        default: false
        }
    }
}
