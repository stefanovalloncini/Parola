import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Segment commands without the hover strip", .serialized)
struct SegmentCommandsTests {
    let model: AppModel

    init() {
        model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("segmentcommands"))
        model.transcript = SegmentEditingTests.makeTranscript(["Hello world.", "Second segment.", "Third one."])
    }

    @Test("a click on a card with no audio still chooses it for the menus")
    func clickChoosesWithoutAudio() throws {
        let segment = try #require(model.transcript?.segments[1])
        #expect(model.player == nil)
        model.chooseSegment(segment)
        #expect(model.focusedSegmentIDForCommands == 1)
        #expect(model.hasCurrentSegment)
    }

    @Test("Edit Segment from Paragraphs brings the segments forward and asks that card for its field")
    func editFromParagraphs() throws {
        model.settings.transcriptDisplayMode = .transcript
        model.chooseSegment(try #require(model.transcript?.segments[2]))

        model.editFocusedSegment()

        #expect(model.settings.transcriptDisplayMode == .segments)
        #expect(model.transcriptPaneMode == .transcript)
        #expect(model.pendingSegmentEditID == 2)
        #expect(model.pendingRevealSegmentID == 2)
    }

    @Test("a pending edit is dropped once another segment is chosen")
    func pendingEditFollowsTheChoice() throws {
        model.chooseSegment(try #require(model.transcript?.segments[0]))
        model.editFocusedSegment()
        model.chooseSegment(try #require(model.transcript?.segments[1]))
        #expect(model.pendingSegmentEditID == nil)
    }

    @Test("Split Segment and Merge with Next Segment act on the chosen segment, and Merge stops at the last")
    func splitAndMergeTheChosenSegment() throws {
        model.chooseSegment(try #require(model.transcript?.segments[0]))
        model.splitFocusedSegment()
        #expect(model.transcript?.segments.count == 4)
        #expect(model.transcript?.segments.first?.text == "Hello")

        model.chooseSegment(try #require(model.transcript?.segments[0]))
        #expect(model.focusedSegmentHasNext)
        model.mergeFocusedSegmentWithNext()
        #expect(model.transcript?.segments.count == 3)
        #expect(model.transcript?.segments.first?.text == "Hello world.")

        model.chooseSegment(try #require(model.transcript?.segments.last))
        #expect(!model.focusedSegmentHasNext)
    }

    @Test("after a split the menus act on the half the clock sits on, not on the id the split retired")
    func splitKeepsTheChoiceOnAHalf() throws {
        model.chooseSegment(try #require(model.transcript?.segments[1]))
        model.splitFocusedSegment()
        let firstHalf = try #require(model.transcript?.segments[1])
        #expect(firstHalf.text == "Second")
        #expect(model.focusedSegmentIDForCommands == firstHalf.id)
        #expect(model.favoriteTargetSegmentID == firstHalf.id)

        model.mergeFocusedSegmentWithNext()
        #expect(model.transcript?.segments.map(\.text) == ["Hello world.", "Second segment.", "Third one."])
    }

    @Test("Delete Segment removes the chosen segment and lets go of the choice")
    func deleteTheChosenSegment() throws {
        model.chooseSegment(try #require(model.transcript?.segments[1]))
        model.deleteFocusedSegment()
        let ids = model.transcript?.segments.map(\.id)
        #expect(ids == [0, 2])
        #expect(model.focusedSegmentIDForCommands == nil)
    }

    @Test("Add Note… opens the note sheet for the chosen segment of a saved transcript")
    func noteTheChosenSegment() throws {
        model.selectedEntryID = "entry"
        model.chooseSegment(try #require(model.transcript?.segments[2]))
        model.noteFocusedSegment()
        #expect(model.editingSegmentNote?.segment.id == 2)
    }

    @Test("with nothing chosen the commands do nothing")
    func nothingChosen() {
        model.editFocusedSegment()
        model.deleteFocusedSegment()
        #expect(model.pendingSegmentEditID == nil)
        #expect(model.transcript?.segments.count == 3)
    }

    @Test("the playing segment moving on re-runs neither the Read Aloud menu's items nor Merge with Next Segment")
    func segmentMovesLeaveTheMenusAlone() async {
        let hosted = HostedWindow(VStack {
            ReadAloudMenuItems(kind: .transcript)
            TranscriptCommands(model: model)
        }.environment(model), width: 500, height: 1400)
        defer { hosted.close() }
        model.currentSegmentID = 0
        await Task.yield()
        hosted.host.layoutSubtreeIfNeeded()
        let built = BodyProbe.counts(for: model)
        #expect(built["ReadAloudMenuItems", default: 0] > 0 && built["MergeSegmentMenuItem", default: 0] > 0, "\(built)")

        BodyProbe.reset(for: model)
        for id in [1, 0, 1] {
            model.currentSegmentID = id
            await Task.yield()
            hosted.host.layoutSubtreeIfNeeded()
        }
        let counts = BodyProbe.counts(for: model)
        #expect(counts["ReadAloudMenuItems", default: 0] == 0, "\(counts)")
        #expect(counts["MergeSegmentMenuItem", default: 0] == 0, "\(counts)")
        model.currentSegmentID = 2
        #expect(!model.focusedSegmentHasNext)
    }

    private func hostCard(_ index: Int) throws -> HostedWindow {
        let segment = try #require(model.transcript?.segments[index])
        let card = SegmentCardSlot(
            host: .main(model), segment: segment, hoveredSpeaker: .constant(nil), confidenceBucket: nil, qcIssues: [],
            translation: nil, translationSideBySide: false, isLast: index == 2
        )
        .environment(model)
        .frame(width: 600)
        return HostedWindow(card, width: 600, height: 200)
    }

    @Test("VoiceOver reaches every segment action on the card, with the strip hidden")
    func cardCarriesNamedActions() throws {
        model.selectedEntryID = "entry"
        let hosted = try hostCard(0)
        defer { hosted.close() }
        let actions = Set(HostedAccessibility.elements(in: hosted.host).flatMap(\.actions))
        for name in ["Edit Segment", "Favorite", "Add Note…", "Copy Segment", "Split Segment", "Merge with Next Segment", "Delete Segment"] {
            #expect(actions.contains(name), "missing \(name)")
        }
    }

    @Test("on a wide window the cards keep the reading width Paragraphs keeps, centred")
    func cardsKeepTheReadingWidth() {
        let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 1400, height: 600)
        defer { hosted.close() }
        let cards = HostedAccessibility.elements(in: hosted.host).filter { $0.actions.contains("Edit Segment") }
        #expect(cards.count == 3)
        let window = hosted.window.frame
        for card in cards {
            #expect(card.frame.width <= DS.Size.readingWidth + 0.5, "card is \(card.frame.width)pt wide")
            #expect(abs(card.frame.midX - window.midX) < 1, "card is off centre")
        }
    }

    @Test("the card for a pending edit opens its field and clears the request")
    func cardTakesThePendingEdit() throws {
        model.pendingSegmentEditID = 1
        let hosted = try hostCard(1)
        defer { hosted.close() }
        hosted.host.layoutSubtreeIfNeeded()
        #expect(model.pendingSegmentEditID == nil)
    }

    @Test("a card leaves another segment's pending edit alone")
    func otherCardsIgnoreThePendingEdit() throws {
        model.pendingSegmentEditID = 2
        let hosted = try hostCard(1)
        defer { hosted.close() }
        #expect(model.pendingSegmentEditID == 2)
    }
}
