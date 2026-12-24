import AppKit
import Foundation
import ParolaCore
import SwiftUI
import Testing
@testable import Parola
import ParolaTestSupport

/// The paragraph menu in Paragraphs and the text view that raises it instead of the system's text menu.
@MainActor
@Suite("Transcript text menus", .serialized)
struct TranscriptTextMenuTests {
    private func titles(_ groups: [[MenuActionItem]]) -> [String] {
        let menu = NSHostingMenu(rootView: MenuActionGroups(groups: groups))
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    private func enabledTitles(_ groups: [[MenuActionItem]]) -> [String] {
        let items = Array(groups.joined())
        return zip(titles(groups), items).filter { $0.1.isEnabled() }.map(\.0)
    }

    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("TranscriptTextMenuTests-\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    private func mainModel(_ label: String, texts: [String], speakers: [String?]) async throws -> AppModel {
        let model = EntryWindowTestSupport.makeModel(label)
        let entry = try await EntryWindowTestSupport.seed(model, texts: texts, speakers: speakers, audio: nil)
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        return model
    }

    private func context(selection: String? = nil, link: Int? = nil) -> TranscriptTextMenuContext {
        TranscriptTextMenuContext(
            selectedText: selection,
            link: link.flatMap { URL(string: "parola-seek://\($0)") },
            lookUp: selection == nil ? nil : {}
        )
    }

    private func menu(_ model: AppModel, host: TranscriptHost, segment: Int, _ context: TranscriptTextMenuContext, board: NSPasteboard) -> ParagraphMenu {
        ParagraphMenu(
            segment: host.transcript?.segments.first { $0.id == segment },
            context: context,
            turnText: "Ada\nalpha one beta two",
            isOneVoice: false,
            host: host,
            model: model,
            pasteboard: board
        )
    }

    @Test("with nothing selected the main window offers the place, the turn and the notes")
    func mainWindowWithoutSelection() async throws {
        let model = try await mainModel("text-menu-main", texts: ["alpha one", "beta two"], speakers: ["Ada", "Ada"])
        model.installPlayer(for: URL(fileURLWithPath: "/tmp/TranscriptTextMenuTests.m4a"))
        let groups = menu(model, host: .main(model), segment: 1, context(link: 1), board: pasteboard()).groups
        #expect(titles(groups) == [
            "Play from Here", "Read Aloud from Here", "Add Flag Here", "Start Chapter Here", "Copy Turn", "Copy Link", "Edit Segment",
            "Add Note…", "Favorite", "Ignore This Phrase…",
        ])
        #expect(!titles(groups).contains { $0.contains("Look Up") || $0.contains("Services") || $0.contains("Share") })
    }

    @Test("a selection is what Copy takes, and Look Up names it")
    func mainWindowWithSelection() async throws {
        let model = try await mainModel("text-menu-selection", texts: ["alpha one", "beta two"], speakers: ["Ada", "Ada"])
        let board = pasteboard()
        let groups = menu(model, host: .main(model), segment: 0, context(selection: "one beta", link: 0), board: board).groups
        #expect(titles(groups) == [
            "Read Aloud from Here", "Add Flag Here", "Start Chapter Here", "Copy", "Copy with Speaker Name", "Copy Link", "Look Up “one beta”",
            "Edit Segment", "Add Note…", "Favorite",
            "Ignore This Phrase…",
        ])
        groups.joined().first { $0.id == "copy" }?.perform()
        #expect(board.string(forType: .string) == "one beta")
    }

    @Test("with nothing selected Copy takes the whole turn")
    func copyTakesTheTurn() async throws {
        let model = try await mainModel("text-menu-turn", texts: ["alpha one", "beta two"], speakers: ["Ada", "Ada"])
        let board = pasteboard()
        let groups = menu(model, host: .main(model), segment: 0, context(link: 0), board: board).groups
        groups.joined().first { $0.id == "copy" }?.perform()
        #expect(board.string(forType: .string) == "Ada\nalpha one beta two")
        groups.joined().first { $0.id == "copyLink" }?.perform()
        let link = try #require(board.string(forType: .string))
        #expect(link.contains("entry=\(model.selectedEntryID ?? "")"))
        #expect(link.hasSuffix("t=0.00"))
    }

    @Test("a note already there is edited, and a favorite unfavorited")
    func noteAndFavoriteFollowTheSegment() async throws {
        let model = try await mainModel("text-menu-annotated", texts: ["alpha one", "beta two"], speakers: [nil, nil])
        model.setSegmentNote("remember", segmentID: 1)
        _ = try await model.setSegmentFavorite(1, isFavorite: true)
        _ = await waitUntil { model.currentSegmentNote(for: 1) == "remember" }
        let groups = menu(model, host: .main(model), segment: 1, context(link: 1), board: pasteboard()).groups
        #expect(titles(groups).suffix(3) == ["Edit Note…", "Unfavorite", "Ignore This Phrase…"])
    }

    @Test("a viewer window offers what leaves the document alone")
    func viewerLeavesTheDocumentAlone() async throws {
        let model = EntryWindowTestSupport.makeModel("text-menu-viewer")
        let entry = try await EntryWindowTestSupport.seed(model, texts: ["alpha one", "beta two"], speakers: [nil, nil], audio: nil)
        let session = await EntryWindowTestSupport.openSession(model, entry)
        defer { model.releaseEntryWindow(session) }
        let host = TranscriptHost.viewer(session)
        #expect(titles(menu(model, host: host, segment: 0, context(link: 0), board: pasteboard()).groups) == ["Copy Turn", "Copy Link"])
        #expect(titles(menu(model, host: host, segment: 0, context(selection: "alpha", link: 0), board: pasteboard()).groups)
            == ["Copy", "Copy Link", "Look Up “alpha”"])
    }

    @Test("Copy Link waits for a library entry")
    func copyLinkNeedsAnEntry() {
        let model = EntryWindowTestSupport.makeModel("text-menu-unsaved")
        model.transcript = EntryWindowTestSupport.transcript(texts: ["alpha"], speakers: [nil])
        let groups = menu(model, host: .main(model), segment: 0, context(link: 0), board: pasteboard()).groups
        #expect(!enabledTitles(groups).contains("Copy Link"))
        #expect(!enabledTitles(groups).contains("Favorite"))
        #expect(titles(groups).contains("Copy Turn"))
    }

    @Test("a turn the caps split is copied whole, and the next turn left out")
    func turnTextSpansItsChunks() {
        let segments = (0..<5).map { index in
            TranscriptSegment(id: index, start: Double(index), end: Double(index) + 0.9, text: "Line \(index).", speaker: index < 3 ? "A" : "B")
        }
        let chunks = ContinuousChunks.build(
            segments: segments, useSpeakerColor: true, primaryText: .primary, favoriteColor: .yellow, favorites: [],
            translations: [:], translationColor: .secondary, softCap: 1, hardCap: 1
        )
        #expect(chunks.count == 5)
        #expect(ContinuousChunks.turnText(at: 1, in: chunks) == "A\nLine 0.\n\nLine 1.\n\nLine 2.")
        #expect(ContinuousChunks.turnText(at: 3, in: chunks) == "B\nLine 3.\n\nLine 4.")
    }

    @Test("the translation's Copy takes the translated turn, and each translated sentence names its own segment")
    func translationActsOnItself() {
        let segments = (0..<4).map { index in
            TranscriptSegment(id: index, start: Double(index), end: Double(index) + 0.9, text: "Riga \(index).", speaker: index < 3 ? "A" : "B")
        }
        let translations = Dictionary(uniqueKeysWithValues: (0..<4).map { ($0, "Line \($0).") })
        let split = ContinuousChunks.build(
            segments: segments, useSpeakerColor: true, primaryText: .primary, favoriteColor: .yellow, favorites: [],
            translations: translations, translationColor: .secondary, softCap: 1, hardCap: 1
        )
        #expect(ContinuousChunks.turnText(at: 1, in: split, translated: true) == "A\nLine 0.\n\nLine 1.\n\nLine 2.")
        #expect(ContinuousChunks.turnText(at: 1, in: split) == "A\nRiga 0.\n\nRiga 1.\n\nRiga 2.")

        let whole = ContinuousChunks.build(
            segments: segments, useSpeakerColor: true, primaryText: .primary, favoriteColor: .yellow, favorites: [],
            translations: translations, translationColor: .secondary
        )
        let links = whole[0].translation?.runs.compactMap(\.link).map(\.absoluteString)
        #expect(links == ["parola-seek://0", "parola-seek://1", "parola-seek://2"])
    }

    @Test("a selection stays only while the words do: a star put in front of it collapses it, a new size keeps it")
    func selectionFollowsTheWords() {
        let segments = [
            TranscriptSegment(id: 0, start: 0, end: 1, text: "alpha one"),
            TranscriptSegment(id: 1, start: 1, end: 2, text: "beta two"),
        ]
        func chunk(favorites: Set<Int>) -> AttributedString {
            ContinuousChunks.build(
                segments: segments, useSpeakerColor: false, primaryText: .primary, favoriteColor: .yellow, favorites: favorites,
                translations: [:], translationColor: .secondary
            )[0].text
        }
        let view = TranscriptNSTextView.make()
        let style = TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary)
        view.show(chunk(favorites: []), style: style)
        view.setSelectedRange((view.string as NSString).range(of: "beta two"))
        #expect(view.selectedText == "beta two")

        view.show(chunk(favorites: [1]), style: style)
        #expect(view.string.contains("★"))
        #expect(view.selectedText == nil)

        view.setSelectedRange((view.string as NSString).range(of: "beta two"))
        view.show(chunk(favorites: [1]), style: TranscriptTextStyle(step: TranscriptTextStep(2), serif: false, color: .primary))
        #expect(view.selectedText == "beta two")
    }

    @Test("transcript text is never edited, so it checks no spelling or grammar and substitutes and detects nothing, whatever the user's text settings")
    func textRunsNoChecking() {
        let view = TranscriptNSTextView.make()
        #expect(view.enabledTextCheckingTypes == 0)
        #expect(!view.isContinuousSpellCheckingEnabled)
        #expect(!view.isGrammarCheckingEnabled)
        #expect(!view.isAutomaticSpellingCorrectionEnabled)
        #expect(!view.isAutomaticTextReplacementEnabled)
        #expect(!view.isAutomaticTextCompletionEnabled)
        #expect(!view.isAutomaticQuoteSubstitutionEnabled)
        #expect(!view.isAutomaticDashSubstitutionEnabled)
        #expect(!view.isAutomaticDataDetectionEnabled)
        #expect(!view.isAutomaticLinkDetectionEnabled)
    }

    @Test("turning checking off in transcript text leaves every other text view's checking as the user's settings have it")
    func otherTextKeepsItsChecking() {
        func checking(_ view: NSTextView) -> [Bool] {
            [view.isContinuousSpellCheckingEnabled, view.isGrammarCheckingEnabled, view.isAutomaticSpellingCorrectionEnabled,
             view.isAutomaticTextReplacementEnabled, view.isAutomaticQuoteSubstitutionEnabled, view.isAutomaticDashSubstitutionEnabled,
             view.isAutomaticDataDetectionEnabled, view.isAutomaticLinkDetectionEnabled]
        }
        let before = NSTextView()
        _ = TranscriptNSTextView.make()
        let after = NSTextView()
        #expect(checking(after) == checking(before))
        #expect(after.enabledTextCheckingTypes == before.enabledTextCheckingTypes)
    }

    @Test("a highlight box is one line tall on every line, the last one included")
    func highlightLeavesTheLineSpacingOut() throws {
        let step = TranscriptTextStep(0)
        let style = TranscriptTextStyle(step: step, serif: false, color: .black)
        var text = AttributedString(Array(repeating: "same", count: 40).joined(separator: " "))
        let wash = Color(red: 1, green: 0, blue: 0)
        let first = try #require(text.range(of: "same"))
        let last = try #require(text.range(of: "same", options: .backwards))
        text[first].backgroundColor = wash
        text[last].backgroundColor = wash
        let view = TranscriptNSTextView.make()
        view.appearance = NSAppearance(named: .aqua)
        view.show(text, style: style)
        view.frame = NSRect(x: 0, y: 0, width: 240, height: view.height(forWidth: 240))
        let lineHeight = try #require(view.layoutManager).defaultLineHeight(for: style.font)
        #expect(view.bounds.height > 3 * lineHeight)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        let boxes = Self.washedRowRuns(rep).map { CGFloat($0) / scale }
        #expect(boxes.count == 2)
        for box in boxes {
            #expect(abs(box - lineHeight) <= 1.5, "box \(box) pt, line \(lineHeight) pt, spacing \(step.leading) pt")
        }
    }

    @Test("a card's text with a selection offers Copy and Look Up first, then the card's own items; without one, the card's items")
    func cardTextMenuWithAndWithoutSelection() throws {
        let model = EntryWindowTestSupport.makeModel("text-menu-card")
        let segment = TranscriptSegment(id: 0, start: 0, end: 2, text: "alpha beta gamma")
        let hosted = HostedWindow(Self.card(segment, playback: TranscriptPlayback()).environment(model), width: 600, height: 240)
        defer { hosted.close() }
        let text = try #require(Self.textViews(in: hosted.host).first)
        let cardItems = [
            "Read Aloud from Here", "Add Flag Here", "Start Chapter Here", "Edit Segment", "Add Note…", "Favorite", "Copy Segment", "Copy Timestamp",
            "Copy Link to This Segment", "Nudge Timing…", "Split Segment", "Merge with Next Segment", "Add Segment Below", "Assign This Segment to",
            "Ignore This Phrase…", "Delete Segment",
        ]
        let plain = try #require(text.menu(for: Self.rightClick(on: text, at: 2)))
        #expect(Self.titles(of: plain) == cardItems)

        text.setSelectedRange((text.string as NSString).range(of: "beta"))
        let selected = try #require(text.menu(for: Self.rightClick(on: text, at: 7)))
        #expect(Self.titles(of: selected) == ["Copy", "Look Up “beta”"] + cardItems)
        #expect(!selected.allowsContextMenuPlugIns)
        #expect(!selected.automaticallyInsertsWritingToolsItems)
        #expect(text.selectedText == "beta")
    }

    @Test("the current card's text under karaoke offers what the card is now, not what it was", arguments: [true, false])
    func karaokeTextMenuFollowsTheCard(timedWords: Bool) async throws {
        let model = EntryWindowTestSupport.makeModel("text-menu-karaoke-\(timedWords)")
        let inputs = KaraokeCardInputs()
        let harness = KaraokeCardHarness(inputs: inputs, segment: Self.karaokeSegment(timedWords: timedWords), playback: TranscriptPlayback())
        let hosted = HostedWindow(harness.environment(model), width: 600, height: 240)
        defer { hosted.close() }
        let before = try #require(Self.textViews(in: hosted.host).first)
        let first = try #require(before.menu(for: Self.rightClick(on: before, at: 1)))
        #expect(Self.titles(of: first).contains("Favorite"))

        inputs.isFavorite = true
        await waitUntil(timeoutMs: 5000) {
            HostedAccessibility.elements(in: hosted.host).contains { $0.identifier?.hasSuffix("Card.Badge.Favorite") == true }
        }
        hosted.host.layoutSubtreeIfNeeded()
        let after = try #require(Self.textViews(in: hosted.host).first)
        let second = try #require(after.menu(for: Self.rightClick(on: after, at: 1)))
        let shown = Self.titles(of: second)
        #expect(shown.contains("Unfavorite"))
        #expect(!shown.contains("Favorite"))
    }

    @Test("on the current word-karaoke card a ⌘- or ⇧-click on a word picks the row, and a plain click seeks the word")
    func modifiedClicksPickOnWordKaraoke() throws {
        let model = EntryWindowTestSupport.makeModel("text-menu-karaoke-pick")
        let picks = PickLog()
        let card = Self.card(
            Self.karaokeSegment(timedWords: true), isCurrent: true, karaoke: true, playback: TranscriptPlayback(),
            onPick: { picks.all.append($0) }
        )
        let hosted = HostedWindow(card.environment(model), width: 600, height: 240)
        defer { hosted.close() }
        let text = try #require(Self.textViews(in: hosted.host).first)
        let word = URL(string: "parola-seek-time://0.5")
        text.handlers.onClick?(word, [.command])
        text.handlers.onClick?(word, [.shift])
        text.handlers.onClick?(word, [])
        #expect(picks.all == [.toggle, .extend])
    }

    @Test("a ⌘- or ⇧-click on a karaoke word takes its own mouse-up, so the card's tap never sees a plain click")
    func modifiedClickTakesItsMouseUp() throws {
        let model = EntryWindowTestSupport.makeModel("text-menu-karaoke-modified-click")
        let picks = PickLog()
        let card = Self.card(
            Self.karaokeSegment(timedWords: true), isCurrent: true, karaoke: true, playback: TranscriptPlayback(),
            onPick: { picks.all.append($0) }
        )
        let hosted = HostedWindow(card.environment(model), width: 600, height: 240)
        defer { hosted.close() }
        let text = try #require(Self.textViews(in: hosted.host).first)
        let word = text.convert(NSPoint(x: 4, y: 4), to: nil)
        for modifiers: NSEvent.ModifierFlags in [.command, .shift] {
            try click(hosted.window, count: 1, at: word, modifiers: modifiers)
            #expect(NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) == nil)
        }
        #expect(picks.all == [.toggle, .extend])
    }

    @Test("after a click on a card's text, ↓ and ↑ move the row focus, Return plays that row and E opens its editor")
    func segmentKeysPassTheCardText() async throws {
        let (model, hosted) = try await hostedSegments("text-menu-segment-keys")
        defer { hosted.close() }
        let first = try #require(Self.textViews(in: hosted.host).first { $0.string == "alpha one" })
        try click(hosted.window, count: 1, at: first.convert(NSPoint(x: 4, y: 4), to: nil))
        #expect(model.playback.currentSegmentID == 0)
        // In a key window a second click on the focused row's text leaves it the keys; this window can't become key.
        #expect(hosted.window.makeFirstResponder(first))

        try Self.press(.down, in: hosted.window)
        #expect(model.playback.keyFocusedSegmentID == 1, "↓ moves the row focus off the clicked text")
        try Self.press(.down, in: hosted.window)
        try Self.press(.up, in: hosted.window)
        #expect(model.playback.keyFocusedSegmentID == 1, "↓ then ↑ come back to the same row")
        try Self.press(.return, in: hosted.window)
        #expect(model.playback.currentSegmentID == 1, "Return plays the focused row")
        try Self.press(.e, in: hosted.window)
        let editing = await waitUntil { (hosted.window.firstResponder as? NSTextView)?.isEditable == true }
        #expect(editing, "E opens an editor")
        #expect((hosted.window.firstResponder as? NSTextView)?.string == "beta two", "E opens the focused row's editor")
    }

    @Test("the segment editor keeps its keys: a digit and E type into it, and ↓ moves no row focus")
    func segmentEditorKeepsItsKeys() async throws {
        let (model, hosted) = try await hostedSegments("text-menu-segment-editor-keys")
        defer { hosted.close() }
        model.pendingSegmentEditID = 2
        let editing = await waitUntil { (hosted.window.firstResponder as? NSTextView)?.isEditable == true }
        let editor = try #require(hosted.window.firstResponder as? NSTextView, "the editor opened")
        #expect(editing)
        let focused = model.playback.keyFocusedSegmentID

        try Self.press(.two, in: hosted.window)
        try Self.press(.e, in: hosted.window)
        try Self.press(.down, in: hosted.window)
        #expect(editor.string.contains("2e"), "typed: \(editor.string.debugDescription)")
        #expect(model.transcript?.segments.map(\.speaker) == ["Ada", "Bo", "Ada"], "no digit gave the row a speaker")
        #expect(model.playback.keyFocusedSegmentID == focused, "↓ stays in the editor")
    }

    @Test("the menu the text view hands AppKit holds only our items, and AppKit may add none of its own")
    func textViewMenuTurnsOffSystemItems() throws {
        let view = TranscriptNSTextView.make()
        view.show(AttributedString("alpha beta"), style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: view.height(forWidth: 300))
        view.handlers.menu = { _ in [[MenuActionItem(id: "mine", title: Text(verbatim: "Mine"))]] }
        view.setSelectedRange(NSRange(location: 6, length: 4))
        let menu = try #require(view.menu(for: Self.rightClick(on: view, at: 7)))
        #expect(Self.titles(of: menu) == ["Mine"])
        #expect(!menu.allowsContextMenuPlugIns)
        #expect(!menu.automaticallyInsertsWritingToolsItems)
    }

    @Test("a width SwiftUI only asked about never stays on the text it draws")
    func probedWidthLeavesTheDrawnWidthAlone() throws {
        let view = TranscriptNSTextView.make()
        view.show(AttributedString(String(repeating: "word ", count: 80)), style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: view.height(forWidth: 300))
        _ = view.height(forWidth: 200)
        _ = view.height(forWidth: 300)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        #expect(try #require(view.textContainer).size.width == 300)
    }

    @Test("a text view a row gave up comes back blank for the next row")
    func poolHandsBackBlankViews() {
        let view = TranscriptTextViewPool.take()
        view.show(AttributedString("alpha beta"), style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        view.setSelectedRange(NSRange(location: 0, length: 5))
        view.handlers.onClick = { _, _ in }
        TranscriptTextViewPool.give(view)
        let again = TranscriptTextViewPool.take()
        #expect(again === view)
        #expect(again.string.isEmpty)
        #expect(again.selectedText == nil)
        #expect(again.handlers.onClick == nil)
    }

    @Test("the text takes no drops, so a file dropped on the transcript still reaches the window's drop zone")
    func textTakesNoDrops() {
        #expect(TranscriptNSTextView.make().registeredDraggedTypes.isEmpty)
    }

    @Test("the text view's own menu holds only our items, and a copy is plain text")
    func textViewMenuIsOurs() throws {
        let view = TranscriptNSTextView.make()
        var text = AttributedString("alpha beta")
        text.link = URL(string: "parola-seek://7")
        view.show(text, style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        view.frame = NSRect(x: 0, y: 0, width: 300, height: view.height(forWidth: 300))
        var seen: TranscriptTextMenuContext?
        view.handlers.menu = { context in
            seen = context
            return [[MenuActionItem(id: "mine", title: Text(verbatim: "Mine"))]]
        }
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(view.menu(for: event))
        menu.update()
        #expect(menu.items.map(\.title) == ["Mine"])
        #expect(!menu.allowsContextMenuPlugIns)
        #expect(seen?.selectedText == nil)
        #expect(seen?.link?.absoluteString == "parola-seek://7")

        view.setSelectedRange(NSRange(location: 0, length: 5))
        #expect(view.menuContext(clickedAt: 1).selectedText == "alpha")
        #expect(view.writablePasteboardTypes == [.string])
        let board = pasteboard()
        view.copySelection(to: board)
        #expect(board.string(forType: .string) == "alpha")
        #expect(board.data(forType: .rtf) == nil)
    }

    @Test("VoiceOver lists the paragraph menu's enabled items as the text's actions, in order")
    func textViewActionsFollowTheMenu() {
        let view = TranscriptNSTextView.make()
        view.show(AttributedString("alpha"), style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        view.handlers.menu = { _ in
            [
                [MenuActionItem(id: "a", title: Text(verbatim: "First"))],
                [MenuActionItem(id: "b", title: Text(verbatim: "Dimmed"), isEnabled: { false }), MenuActionItem(id: "c", title: Text(verbatim: "Second"))],
            ]
        }
        #expect(view.accessibilityCustomActions()?.map(\.name) == ["First", "Second"])
    }

    @Test("a recolour keeps the selection and the measured height; new words re-measure")
    func recolourKeepsLayout() {
        let view = TranscriptNSTextView.make()
        let style = TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary)
        var text = AttributedString(String(repeating: "word ", count: 80))
        view.show(text, style: style)
        let height = view.height(forWidth: 200)
        #expect(height > view.height(forWidth: 2000))
        view.setSelectedRange(NSRange(location: 5, length: 4))
        text.foregroundColor = .red
        view.show(text, style: style)
        #expect(view.selectedRange() == NSRange(location: 5, length: 4))
        #expect(view.height(forWidth: 200) == height)
        view.show(AttributedString("word"), style: style)
        #expect(view.height(forWidth: 200) < height)
        view.show(AttributedString("word"), style: TranscriptTextStyle(step: TranscriptTextStep(3), serif: true, color: .primary))
        #expect(view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == TranscriptTextStyle(step: TranscriptTextStep(3), serif: true, color: .primary).font)
    }

    @Test("a click on the text reaches its own handler once and never the tap gestures around it")
    func clickReachesTheTextOnly() throws {
        let counts = ClickCounts()
        let hosted = hostedText(counts)
        defer { hosted.close() }
        try click(hosted.window, count: 1)
        #expect(counts.clicks.map { $0?.absoluteString } == ["parola-seek://3"])
        #expect(counts.taps == 0)
    }

    @Test("a double click asks for the edit hint once, and the second click seeks nothing")
    func doubleClickAsksForTheEditHint() throws {
        let counts = ClickCounts()
        let hosted = hostedText(counts)
        defer { hosted.close() }
        try click(hosted.window, count: 1)
        try click(hosted.window, count: 2)
        #expect(counts.doubleClicks == 1)
        #expect(counts.clicks.count == 1)
        #expect(counts.taps == 0)
    }

    @Test("search and karaoke colours carry over, and a seek link draws as text AppKit never follows")
    func highlightsSurviveTheConversion() throws {
        var text = AttributedString("alpha beta gamma")
        text.link = URL(string: "parola-seek://2")
        let beta = try #require(text.range(of: "beta"))
        text[beta].backgroundColor = .yellow
        text[beta].foregroundColor = .red
        let converted = TranscriptTextConversion.attributed(
            text, style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary)
        )
        #expect(converted.attribute(.backgroundColor, at: 7, effectiveRange: nil) as? NSColor == TranscriptTextConversion.nsColor(.yellow))
        #expect(converted.attribute(.foregroundColor, at: 7, effectiveRange: nil) as? NSColor == TranscriptTextConversion.nsColor(.red))
        #expect(converted.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(converted.attribute(.link, at: 0, effectiveRange: nil) == nil)
        #expect((converted.attribute(.transcriptSeek, at: 0, effectiveRange: nil) as? URL)?.absoluteString == "parola-seek://2")
    }

    private func hostedText(_ counts: ClickCounts) -> HostedWindow {
        var text = AttributedString(String(repeating: "alpha ", count: 20))
        text.link = URL(string: "parola-seek://3")
        let handlers = TranscriptTextHandlers(
            onClick: { url, _ in counts.clicks.append(url) },
            onDoubleClick: { counts.doubleClicks += 1 }
        )
        let view = VStack {
            TranscriptTextView(text: text, handlers: handlers)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .frame(width: 300, height: 200)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { counts.taps += 1 })
        return HostedWindow(view, width: 300, height: 200)
    }

    private func click(
        _ window: NSWindow, count: Int, at point: NSPoint = NSPoint(x: 20, y: 190), modifiers: NSEvent.ModifierFlags = []
    ) throws {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: count, pressure: 0
        ))
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    private func hostedSegments(_ label: String) async throws -> (AppModel, HostedWindow) {
        let model = try await mainModel(label, texts: ["alpha one", "beta two", "gamma three"], speakers: ["Ada", "Bo", "Ada"])
        let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 600)
        let drawn = await waitUntil { Self.textViews(in: hosted.host).count == 3 }
        #expect(drawn)
        return (model, hosted)
    }

    enum Key {
        case down, up, `return`, e, two

        var code: UInt16 {
            switch self {
            case .down: 125
            case .up: 126
            case .return: 36
            case .e: 14
            case .two: 19
            }
        }

        var characters: String {
            switch self {
            case .down: String(UnicodeScalar(NSDownArrowFunctionKey)!)
            case .up: String(UnicodeScalar(NSUpArrowFunctionKey)!)
            case .return: "\r"
            case .e: "e"
            case .two: "2"
            }
        }

        var modifiers: NSEvent.ModifierFlags { self == .down || self == .up ? [.function, .numericPad] : [] }
    }

    /// The key as its window hands it to the first responder, which offers it to the SwiftUI views around it first.
    static func press(_ key: Key, in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
            isARepeat: false, keyCode: key.code
        ))
        window.sendEvent(event)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    static func card(
        _ segment: TranscriptSegment,
        isFavorite: Bool = false,
        isCurrent: Bool = false,
        karaoke: Bool = false,
        hasPlayer: Bool = false,
        playback: TranscriptPlayback,
        onPick: @escaping (SegmentPick) -> Void = { _ in }
    ) -> SegmentCard {
        SegmentCard(
            segment: segment, isCurrent: isCurrent, translation: nil, translationSideBySide: false, isFavorite: isFavorite,
            note: nil, speakerColor: nil, speakerHasPerson: false, matches: [], currentMatchID: nil, isHighlighting: false,
            hasPlayer: hasPlayer, isLast: false, entryID: "entry", monospacedTimestamps: false, karaoke: karaoke, themeRevision: 0,
            isEditable: true, pendingEdit: false, playback: playback, onEditAttempt: nil, onPick: onPick
        )
    }

    /// With timed words the card draws word karaoke; without them, and with a player, the synthetic kind.
    static func karaokeSegment(timedWords: Bool) -> TranscriptSegment {
        let words = timedWords ? [
            WordTiming(id: "0-0", word: "alpha", start: 0, end: 0.5, probability: 1),
            WordTiming(id: "0-1", word: "beta", start: 0.5, end: 1, probability: 1),
        ] : nil
        return TranscriptSegment(id: 0, start: 0, end: 1, text: "alpha beta", words: words)
    }

    static func textViews(in view: NSView) -> [TranscriptNSTextView] {
        (view as? TranscriptNSTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    static func titles(of menu: NSMenu) -> [String] {
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    /// A right-click on the character at `index`, in the coordinates the text view reads it back in.
    static func rightClick(on view: TranscriptNSTextView, at index: Int) throws -> NSEvent {
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = view.textContainerOrigin
        let point = view.convert(NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y), to: nil)
        return try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    /// How many pixel rows each band of the pure red wash covers, top to bottom.
    static func washedRowRuns(_ rep: NSBitmapImageRep) -> [Int] {
        var runs: [Int] = []
        var current = 0
        for y in 0..<rep.pixelsHigh {
            let washed = (0..<rep.pixelsWide).contains { x in
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.alphaComponent > 0.5 && color.redComponent > 0.8 && color.greenComponent < 0.3 && color.blueComponent < 0.3
            }
            if washed {
                current += 1
            } else if current > 0 {
                runs.append(current)
                current = 0
            }
        }
        if current > 0 { runs.append(current) }
        return runs
    }
}

@MainActor
private final class ClickCounts {
    var clicks: [URL?] = []
    var doubleClicks = 0
    var taps = 0
}

@MainActor
private final class PickLog {
    var all: [SegmentPick] = []
}

@MainActor
@Observable
private final class KaraokeCardInputs {
    var isFavorite = false
}

/// The current card under karaoke, paused, re-rendered when its inputs change.
private struct KaraokeCardHarness: View {
    let inputs: KaraokeCardInputs
    let segment: TranscriptSegment
    let playback: TranscriptPlayback

    var body: some View {
        TranscriptTextMenuTests.card(
            segment, isFavorite: inputs.isFavorite, isCurrent: true, karaoke: true, hasPlayer: true, playback: playback
        )
    }
}
