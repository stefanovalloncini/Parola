import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Edits on a selection of segments")
struct SegmentSelectionEditTests {
    let model: AppModel
    let undo = UndoManager()

    init() {
        model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("segment-selection")
        )
        undo.groupsByEvent = false
        model.undoManager = undo
        model.transcript = Transcript(
            segments: (0..<5).map {
                TranscriptSegment(id: $0, start: Double($0) * 2, end: Double($0) * 2 + 2, text: "Line \($0).", speaker: $0 < 3 ? "Ada" : "Bo")
            },
            language: "en",
            modelName: "stub"
        )
    }

    private var texts: [String] { model.transcript?.segments.map(\.text) ?? [] }
    private var speakers: [String?] { model.transcript?.segments.map(\.speaker) ?? [] }

    @Test("merge joins the selected neighbours into the first and leaves the rest")
    func mergeActsOnTheSelectionOnly() {
        #expect(model.canMergeSegments(ids: [1, 2]))
        model.mergeSegments(ids: [1, 2, 3])
        #expect(texts == ["Line 0.", "Line 1. Line 2. Line 3.", "Line 4."])
        #expect(model.transcript?.segments.map(\.id) == [0, 1, 4])
        #expect(model.transcript?.segments[1].end == 8)
    }

    @Test("merge refuses a selection with a gap, a single segment, and ids that aren't there")
    func mergeNeedsAnAdjacentRun() {
        let before = model.transcript
        for ids: Set<Int> in [[0, 2], [3], [1, 9]] {
            #expect(!model.canMergeSegments(ids: ids))
            model.mergeSegments(ids: ids)
        }
        #expect(model.transcript == before)
    }

    @Test("delete drops the selected segments and nothing else, and one undo brings them back")
    func deleteActsOnTheSelectionOnly() {
        let before = model.transcript
        model.deleteSegments(ids: [1, 3])
        #expect(model.transcript?.segments.map(\.id) == [0, 2, 4])
        #expect(texts == ["Line 0.", "Line 2.", "Line 4."])
        undo.undo()
        #expect(model.transcript == before)
    }

    @Test("assigning a speaker changes the selected segments only")
    func assignActsOnTheSelectionOnly() {
        model.assignSpeaker("Bo", toSegmentIDs: [0, 2])
        #expect(speakers == ["Bo", "Ada", "Bo", "Bo", "Bo"])
        model.assignSpeaker(nil, toSegmentIDs: [1])
        #expect(speakers == ["Bo", nil, "Bo", "Bo", "Bo"])
    }

    @Test("an id the transcript doesn't hold changes nothing")
    func unknownIDsAreIgnored() {
        let before = model.transcript
        model.deleteSegments(ids: [42])
        model.assignSpeaker("Bo", toSegmentIDs: [42])
        #expect(model.transcript == before)
    }

    @Test("a number key acts on the focused row, or on the selection that row belongs to")
    func numberKeysTargetTheFocusedRow() {
        var selection = SegmentSelection()
        #expect(selection.targets(forRow: 3) == [3])
        selection.toggle(1)
        selection.extend(to: 2, in: [0, 1, 2, 3])
        #expect(selection.ids == [1, 2])
        #expect(selection.targets(forRow: 2) == [1, 2])
        #expect(selection.targets(forRow: 3) == [3], "a row outside the selection acts alone")
        #expect(SegmentSelection.speaker(forDigit: 2, in: ["Ada", "Bo"]) == .some("Bo"))
        #expect(SegmentSelection.speaker(forDigit: 0, in: ["Ada", "Bo"]) == .some(nil))
        #expect(SegmentSelection.speaker(forDigit: 5, in: ["Ada", "Bo"]) == nil)
    }

    @Test("a new segment follows the one it is added after, in its voice, and opens for typing")
    func addSegmentOpensForTyping() {
        model.addSegment(after: 1)
        let segments = model.transcript?.segments ?? []
        #expect(segments.map(\.id) == [0, 1, 5, 2, 3, 4])
        #expect(segments[2].speaker == "Ada")
        #expect(segments[2].start == segments[1].end)
        #expect(model.pendingSegmentEditID == 5)
    }
}
