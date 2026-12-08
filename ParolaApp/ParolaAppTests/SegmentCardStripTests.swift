import AppKit
import ParolaCore
import SwiftUI
import Testing
@testable import Parola

@MainActor
@Suite("SegmentCard action strip", .serialized)
struct SegmentCardStripTests {
    @Test("the strip shows while the pointer is on the card")
    func showsOnHover() {
        #expect(SegmentCard.showsActionStrip(hovering: true, timingPopoverOpen: false, isEditing: false))
        #expect(!SegmentCard.showsActionStrip(hovering: false, timingPopoverOpen: false, isEditing: false))
    }

    @Test("the strip stays while the timing popover it anchors is open, pointer on the card or not")
    func outlivesTheHoverForThePopover() {
        #expect(SegmentCard.showsActionStrip(hovering: false, timingPopoverOpen: true, isEditing: false))
        #expect(SegmentCard.showsActionStrip(hovering: true, timingPopoverOpen: true, isEditing: false))
    }

    @Test("an inline edit hides the strip whatever else is true")
    func editingHidesIt() {
        for hovering in [true, false] {
            for popoverOpen in [true, false] {
                #expect(!SegmentCard.showsActionStrip(hovering: hovering, timingPopoverOpen: popoverOpen, isEditing: true))
            }
        }
    }

    @Test("VoiceOver's actions on a card are its menu's enabled items, in order")
    func actionsMatchTheMenu() throws {
        let model = EntryWindowTestSupport.makeModel("card-strip-actions")
        let hosted = HostedWindow(Self.card().environment(model), width: 600, height: 200)
        defer { hosted.close() }
        let text = try #require(Self.textViews(in: hosted.host).first)
        let groups = text.handlers.menu(text.menuContext(clickedAt: nil))
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups))
        menu.update()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let enabled = zip(titles, groups.joined()).filter { $0.1.isEnabled() }.map(\.0)
        let card = try #require(HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Edit Segment") })
        #expect(enabled.count >= 10, "the menu built \(titles)")
        #expect(card.actions == enabled)
    }

    @Test("Nudge Timing… from VoiceOver opens the timing popover on a card the pointer never reached, and its strip with it", .timeLimit(.minutes(1)))
    func timingFromVoiceOverOpensThePopover() async throws {
        let model = EntryWindowTestSupport.makeModel("card-strip-timing")
        let hosted = HostedWindow(Self.card().environment(model), width: 600, height: 200)
        defer { hosted.close() }
        let strip = ["Card.Button.Play", "Card.Button.Favorite", "Card.Button.Edit", "Card.Menu.More"]
        #expect(Self.stripLeaves(in: hosted.host, strip).isEmpty)
        let card = try #require(HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Nudge Timing…") })
        #expect(HostedAccessibility.perform("Nudge Timing…", on: card))
        let opened = await waitUntil(timeoutMs: 5000) {
            NSApp.windows.contains { $0.isVisible && Self.isPopover($0) && Self.holdsTiming($0) }
        }
        #expect(opened)
        let shown = await waitUntil(timeoutMs: 5000) { Self.stripLeaves(in: hosted.host, strip) == strip }
        #expect(shown, "the strip read \(Self.stripLeaves(in: hosted.host, strip))")
    }

    @Test("a card the pointer never reached builds no strip")
    func stripIsNotBuiltAtRest() {
        let model = EntryWindowTestSupport.makeModel("card-strip-rest")
        let hosted = HostedWindow(Self.card().environment(model), width: 600, height: 200)
        defer { hosted.close() }
        let faded = hosted.host.subviews.filter { $0.alphaValue == 0 && String(describing: type(of: $0)).contains("GraphicsView") }
        #expect(faded.isEmpty, "the card held \(hosted.host.subviews.map { "\(type(of: $0)) \($0.alphaValue)" })")
    }

    @Test("once the strip has shown it stays built, so a later hover only fades it")
    func stripStaysOnceShown() {
        #expect(!SegmentCard.buildsActionStrip(shownBefore: false, shows: false))
        #expect(SegmentCard.buildsActionStrip(shownBefore: false, shows: true))
        #expect(SegmentCard.buildsActionStrip(shownBefore: true, shows: false))
    }

    private static func card() -> SegmentCard {
        SegmentCard(
            segment: TranscriptSegment(id: 0, start: 1, end: 3, text: "alpha beta gamma"), isCurrent: false, translation: nil,
            translationSideBySide: false, isFavorite: false, note: nil, speakerColor: nil, speakerHasPerson: false, matches: [],
            currentMatchID: nil, isHighlighting: false, hasPlayer: true, isLast: true, entryID: "entry", monospacedTimestamps: false,
            karaoke: false, themeRevision: 0, isEditable: true, pendingEdit: false, playback: TranscriptPlayback(), onEditAttempt: nil
        )
    }

    private static func textViews(in view: NSView) -> [TranscriptNSTextView] {
        (view as? TranscriptNSTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    private static func stripLeaves(in root: NSView, _ leaves: [String]) -> [String] {
        HostedAccessibility.elements(in: root).compactMap { element in
            leaves.first { leaf in element.identifier?.hasSuffix(leaf) == true }
        }
    }

    private static func isPopover(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)).contains("Popover")
    }

    private static func holdsTiming(_ window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        return HostedAccessibility.elements(in: content).contains { $0.identifier?.hasSuffix("Timing.Picker.Fps") == true }
    }
}
