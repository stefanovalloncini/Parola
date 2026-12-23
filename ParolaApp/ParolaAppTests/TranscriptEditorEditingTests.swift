import AppKit
import ParolaCore
import ParolaTestSupport
import SwiftUI
import Testing
@testable import Parola

@Suite("Transcript editor burst")
struct TranscriptEditorBurstTests {
    @Test("a burst falls due one quiet second after its last edit")
    func quietSecond() {
        var burst = TranscriptEditorBurst()
        #expect(!burst.isOpen && !burst.isDue(at: 10))
        burst.edited(NSRange(location: 4, length: 1), delta: 1, ids: [0], at: 0)
        #expect(!burst.isDue(at: 0.5))
        #expect(burst.isDue(at: 1))
        burst.edited(NSRange(location: 5, length: 1), delta: 1, ids: [0], at: 0.8)
        #expect(!burst.isDue(at: 1.5))
        #expect(burst.isDue(at: 1.8))
    }

    @Test("the caret following the typing keeps the burst; a jump or a selection ends it")
    func caretJump() {
        var burst = TranscriptEditorBurst()
        #expect(!burst.endsOnSelection(NSRange(location: 3, length: 0)))
        burst.edited(NSRange(location: 5, length: 1), delta: 1, ids: [0], at: 0)
        #expect(!burst.endsOnSelection(NSRange(location: 6, length: 0)))
        #expect(burst.endsOnSelection(NSRange(location: 2, length: 0)))
        #expect(burst.endsOnSelection(NSRange(location: 6, length: 2)))
        burst.edited(NSRange(location: 5, length: 0), delta: -1, ids: [], at: 0.1)
        #expect(!burst.endsOnSelection(NSRange(location: 5, length: 0)))
    }

    @Test("taking a burst hands over its ids and the range it covers, then starts over")
    func take() {
        var burst = TranscriptEditorBurst()
        burst.touched([3])
        burst.edited(NSRange(location: 20, length: 0), delta: -4, ids: [], at: 0)
        burst.edited(NSRange(location: 5, length: 2), delta: 2, ids: [1], at: 0.2)
        let taken = burst.take()
        #expect(taken == .init(ids: [1, 3], range: NSRange(location: 5, length: 17), typed: true))
        #expect(!burst.isOpen && burst.take() == nil)

        burst.edited(NSRange(location: 8, length: 0), delta: -1, ids: [2], at: 1)
        #expect(burst.take()?.typed == false)
    }

    @Test("the edited range follows later edits before, inside and after it")
    func movedRange() {
        let range = NSRange(location: 10, length: 5)
        #expect(TranscriptEditorBurst.moved(range, by: NSRange(location: 2, length: 3), delta: 3) == NSRange(location: 2, length: 16))
        #expect(TranscriptEditorBurst.moved(range, by: NSRange(location: 12, length: 0), delta: -2) == NSRange(location: 10, length: 3))
        #expect(TranscriptEditorBurst.moved(range, by: NSRange(location: 30, length: 1), delta: 1) == NSRange(location: 10, length: 21))
    }

    @Test("typing takes the segment the caret is in, the one after a boundary space, and a paragraph's own first segment at its start")
    func typingIndex() {
        let string = "One two.\nThree four.\n" as NSString
        func index(_ location: Int, _ length: Int = 0) -> Int? {
            TranscriptEditorBurst.typingIndex(selection: NSRange(location: location, length: length), in: string)
        }
        #expect(index(0) == 0)
        #expect(index(3) == 2)
        #expect(index(4) == 3)
        #expect(index(9) == 9)
        #expect(index(15, 4) == 15)
        #expect(index(string.length) == string.length - 2)
        #expect(TranscriptEditorBurst.typingIndex(selection: NSRange(location: 0, length: 0), in: "") == nil)
    }

    @Test("Return inside a word moves to the word's start; at a space or an edge it stays")
    func wordStart() {
        let string = "One two.\nThree four.\n" as NSString
        #expect(TranscriptEditorBurst.wordStart(6, in: string) == 4)
        #expect(TranscriptEditorBurst.wordStart(4, in: string) == 4)
        #expect(TranscriptEditorBurst.wordStart(3, in: string) == 3)
        #expect(TranscriptEditorBurst.wordStart(11, in: string) == 9)
        #expect(TranscriptEditorBurst.wordStart(0, in: string) == 0)
    }

    @Test("pasted text keeps plain newlines only, and a paragraph end joins with a space unless it is the last")
    func pasteAndJoin() {
        #expect(TranscriptEditorBurst.pasted("a\r\nb\rc\u{2029}d\te") == "a\nb\nc\nd e")
        let string = "One two.\nThree four.\n" as NSString
        #expect(TranscriptEditorBurst.joinRange(caret: 9, forward: false, in: string) == NSRange(location: 8, length: 1))
        #expect(TranscriptEditorBurst.joinRange(caret: 8, forward: true, in: string) == NSRange(location: 8, length: 1))
        #expect(TranscriptEditorBurst.joinRange(caret: 7, forward: true, in: string) == nil)
        #expect(TranscriptEditorBurst.joinRange(caret: 20, forward: true, in: string) == nil)
        #expect(TranscriptEditorBurst.joinRange(caret: 0, forward: false, in: string) == nil)
        #expect(TranscriptEditorBurst.filler(deleting: NSRange(location: 8, length: 1), in: string) == " ")
        #expect(TranscriptEditorBurst.filler(deleting: NSRange(location: 6, length: 5), in: string) == "")
        #expect(TranscriptEditorBurst.filler(deleting: NSRange(location: 3, length: 2), in: string) == "")
    }

    @Test("the caret keeps its place among the visible characters when the text around it is rebuilt")
    func caretAnchor() {
        let before = "Hello there. Thanks for \ncoming.\n" as NSString
        let after = "Hello there. Thanks for\ncoming.\n" as NSString
        let anchor = TranscriptEditorPatch.anchor(25, from: 0, in: before)
        #expect(TranscriptEditorPatch.location(of: anchor, from: 0, in: after) == 24)
        let joined = TranscriptEditorPatch.anchor(13, from: 0, in: "Hello there. Thanks." as NSString)
        #expect(TranscriptEditorPatch.location(of: joined, from: 0, in: "Hello there.\nThanks." as NSString) == 12)
        let word = TranscriptEditorPatch.anchor(12, from: 0, in: "Hello there. Thanks." as NSString)
        #expect(TranscriptEditorPatch.location(of: word, from: 0, in: "Hello there.  Thanks." as NSString) == 12)
    }

    @Test("a delete crosses a boundary when it takes a boundary space or reaches into a second segment")
    func crossing() {
        let text = NSMutableAttributedString(string: "Hello there.", attributes: [.parolaSegment: 0])
        text.append(NSAttributedString(string: " Thanks.", attributes: [.parolaSegment: 1]))
        text.append(NSAttributedString(string: "\n", attributes: [.parolaSegment: 1]))
        text.append(NSAttributedString(string: "Next.\n", attributes: [.parolaSegment: 2]))
        let space = (text.string as NSString).range(of: " Thanks").location
        #expect(TranscriptEditorBurst.deletionCrossesBoundary(NSRange(location: space, length: 1), in: text))
        #expect(!TranscriptEditorBurst.deletionCrossesBoundary(NSRange(location: space + 1, length: 1), in: text))
        #expect(TranscriptEditorBurst.deletionCrossesBoundary(NSRange(location: space - 1, length: 3), in: text))
        #expect(!TranscriptEditorBurst.deletionCrossesBoundary(NSRange(location: 2, length: 3), in: text))
        let next = (text.string as NSString).range(of: "Next").location
        #expect(!TranscriptEditorBurst.deletionCrossesBoundary(NSRange(location: next, length: 1), in: text))
    }
}

@MainActor
@Suite("Transcript editor commit", .serialized)
struct TranscriptEditorCommitTests {
    let model: AppModel
    let undo = UndoManager()

    init() {
        model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("editor-commit"))
        undo.groupsByEvent = false
        model.undoManager = undo
    }

    static func transcript(timed: Bool = true, breakBeforeThanks: Bool? = nil) -> Transcript {
        func segment(_ id: Int, _ text: String, at start: Double, _ speaker: String) -> TranscriptSegment {
            let tokens = text.split(separator: " ").map(String.init)
            let words = tokens.enumerated().map { index, token in
                WordTiming(id: "\(id)-\(index)", word: token, start: start + Double(index) * 0.4, end: start + Double(index) * 0.4 + 0.3,
                           probability: 0.9, speaker: speaker)
            }
            return TranscriptSegment(
                id: id, start: start, end: start + Double(tokens.count) * 0.4, text: text, speaker: speaker, words: timed ? words : nil,
                paragraphBreak: id == 1 ? breakBeforeThanks : nil
            )
        }
        return Transcript(
            segments: [
                segment(0, "Hello there.", at: 0, "Ann"),
                segment(1, "Thanks for coming.", at: 1, "Ann"),
                segment(2, "Glad to be here.", at: 3, "Bo"),
            ],
            language: "en",
            modelName: "stub"
        )
    }

    private func editor() -> (TranscriptEditorController, NSWindow) {
        let controller = TranscriptEditorController(defaults: model.defaults)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = controller.scrollView
        let model = model
        controller.commit = { change in
            model.commitTranscriptText(entryID: change.entryID, runs: change.runs, layout: change.layout, actionName: change.actionName)
        }
        update(controller)
        return (controller, window)
    }

    private func update(_ controller: TranscriptEditorController) {
        let segments = model.transcript?.segments ?? []
        controller.update(
            source: TranscriptEditorSource(
                entryID: model.selectedEntryID, version: model.transcriptVersion, segments: segments,
                options: TranscriptParagraphBuilder.Options(showsSpeakers: true), openings: [:]
            ),
            style: TranscriptEditorRenderTests.style(),
            decor: TranscriptEditorRenderTests.decor(favorites: [], chapters: []),
            current: nil
        )
    }

    private func text(_ controller: TranscriptEditorController) -> String { controller.storage?.string ?? "" }

    @Test("typing commits as one undo step and the editor's own commit leaves the text alone")
    func typingCommit() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let at = (text(controller) as NSString).range(of: "coming").location
        controller.textView.setSelectedRange(NSRange(location: at, length: 0))
        controller.textView.insertText("all ", replacementRange: controller.textView.selectedRange())
        let typed = text(controller)
        #expect(typed == "Hello there. Thanks for all coming.\nGlad to be here.\n")
        #expect(model.transcript?.segments[1].text == "Thanks for coming.")

        controller.endBurst(.idle)
        let committed = try #require(model.transcript)
        #expect(committed.segments.map(\.text) == ["Hello there.", "Thanks for all coming.", "Glad to be here."])
        #expect(committed.segments[1].words?.map(\.word) == ["Thanks", "for", "all", "coming."])
        #expect(undo.undoActionName == "Typing")
        #expect(text(controller) == typed)
        #expect(controller.paragraphs == TranscriptEditorDocument.layout(
            segments: committed.segments, options: TranscriptParagraphBuilder.Options(showsSpeakers: true)
        ).paragraphs)

        let caret = controller.textView.selectedRange()
        update(controller)
        #expect(text(controller) == typed)
        #expect(controller.textView.selectedRange() == caret)

        undo.undo()
        #expect(model.transcript?.segments == Self.transcript().segments)
        #expect(!undo.canUndo)
        update(controller)
        #expect(text(controller) == "Hello there. Thanks for coming.\nGlad to be here.\n")
        #expect(controller.textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    private func caret(_ controller: TranscriptEditorController, before needle: String) -> Int {
        (text(controller) as NSString).range(of: needle).location
    }

    @Test("Return inside a word splits the segment at the word's start, and the second half opens a paragraph")
    func returnInsideWord() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: caret(controller, before: "ming."), length: 0))
        controller.textView.insertNewline(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.text) == ["Hello there.", "Thanks for", "coming.", "Glad to be here."])
        #expect(segments[1].words?.map(\.word) == ["Thanks", "for"])
        #expect(segments[2].words?.map(\.word) == ["coming."])
        #expect(segments[2].paragraphBreak == true)
        #expect(undo.undoActionName == "Split Paragraph")
        #expect(text(controller) == "Hello there. Thanks for\ncoming.\nGlad to be here.\n")
        #expect(controller.paragraphs.count == 3)
        #expect(controller.textView.selectedRange() == NSRange(location: caret(controller, before: "coming."), length: 0))
        undo.undo()
        #expect(model.transcript?.segments == Self.transcript().segments)
    }

    @Test("Return at a segment's edge only stores the break")
    func returnAtEdge() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: caret(controller, before: " Thanks"), length: 0))
        controller.textView.insertNewline(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.id) == [0, 1, 2])
        #expect(segments[1].paragraphBreak == true)
        #expect(text(controller) == "Hello there.\nThanks for coming.\nGlad to be here.\n")
        #expect(controller.textView.selectedRange() == NSRange(location: caret(controller, before: "Thanks"), length: 0))
        #expect(undo.undoActionName == "Split Paragraph")
    }

    @Test("Return in a segment without word timings splits it by its text")
    func returnWithoutTimings() throws {
        model.transcript = Self.transcript(timed: false)
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: caret(controller, before: "r coming"), length: 0))
        controller.textView.insertNewline(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.text) == ["Hello there.", "Thanks", "for coming.", "Glad to be here."])
        #expect(segments.allSatisfy { $0.words == nil })
        #expect(text(controller) == "Hello there. Thanks\nfor coming.\nGlad to be here.\n")
    }

    @Test("Backspace at a paragraph start joins it to one of the same speaker and the break stays gone")
    func joinSameSpeaker() throws {
        model.transcript = Self.transcript(breakBeforeThanks: true)
        let (controller, window) = editor()
        defer { window.close() }
        #expect(text(controller) == "Hello there.\nThanks for coming.\nGlad to be here.\n")
        controller.textView.setSelectedRange(NSRange(location: caret(controller, before: "Thanks"), length: 0))
        controller.textView.deleteBackward(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.text) == Self.transcript().segments.map(\.text))
        #expect(segments[1].paragraphBreak != true)
        #expect(undo.undoActionName == "Join Paragraphs")
        #expect(text(controller) == "Hello there. Thanks for coming.\nGlad to be here.\n")
        #expect(controller.textView.selectedRange() == NSRange(location: caret(controller, before: "Thanks"), length: 0))
        undo.undo()
        #expect(model.transcript?.segments == Self.transcript(breakBeforeThanks: true).segments)
    }

    @Test("Delete at a paragraph end joins the next speaker's paragraph, which takes the first speaker")
    func joinDifferentSpeakers() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let end = caret(controller, before: "\nGlad")
        controller.textView.setSelectedRange(NSRange(location: end, length: 0))
        controller.textView.deleteForward(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.speaker) == ["Ann", "Ann", "Ann"])
        #expect(segments[2].words?.allSatisfy { $0.speaker == "Ann" } == true)
        #expect(undo.undoActionName == "Join Paragraphs")
        #expect(text(controller) == "Hello there. Thanks for coming. Glad to be here.\n")
        #expect(controller.paragraphs.count == 1)
        #expect(controller.textView.selectedRange() == NSRange(location: end, length: 0))
        undo.undo()
        #expect(model.transcript?.segments == Self.transcript().segments)
    }

    @Test("a selection across a paragraph end deletes like any other")
    func selectionAcrossParagraphs() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let from = caret(controller, before: " coming.")
        controller.textView.setSelectedRange(NSRange(location: from, length: caret(controller, before: " be here") - from))
        controller.textView.delete(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.text) == ["Hello there.", "Thanks for", "be here."])
        #expect(segments[2].speaker == "Ann")
        #expect(undo.undoActionName == "Delete")
        #expect(text(controller) == "Hello there. Thanks for be here.\n")
    }

    @Test("pasted text joins the segment at the caret and each newline in it acts as Return")
    func pasteWithNewlines() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let board = NSPasteboard(name: NSPasteboard.Name("parola-editor-paste-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("all\r\nnew ", forType: .string)
        controller.textView.pasteboard = board
        controller.textView.setSelectedRange(NSRange(location: caret(controller, before: "coming"), length: 0))
        controller.textView.paste(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.text) == ["Hello there.", "Thanks for all", "new coming.", "Glad to be here."])
        #expect(segments[2].words?.first?.estimated == true)
        #expect(segments[2].paragraphBreak == true)
        #expect(undo.undoActionName == "Paste")
        #expect(text(controller) == "Hello there. Thanks for all\nnew coming.\nGlad to be here.\n")
        #expect(controller.textView.selectedRange() == NSRange(location: caret(controller, before: "coming."), length: 0))
    }

    @Test("with personal data hidden, words cut from the transcript leave Parola hidden and come back into it as they were")
    func cutAndPasteWhileHiding() async {
        model.transcript = Self.transcript()
        model.settings.hidesPersonalData = true
        model.settings.personalDataWords = "coming"
        let (controller, window) = editor()
        defer { window.close() }
        let board = NSPasteboard(name: NSPasteboard.Name("parola-editor-cut-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        controller.textView.pasteboard = board
        controller.textView.handlers.copying = .hiding(of: { [model] in model.transcript }, from: model)
        let before = text(controller)
        controller.textView.setSelectedRange((before as NSString).range(of: "coming"))
        controller.textView.cut(nil)
        #expect(!text(controller).contains("coming"))
        await waitUntil { board.string(forType: .string) != nil }
        #expect(board.string(forType: .string) == "[HIDDEN]")
        controller.textView.paste(nil)
        #expect(text(controller) == before)
    }

    @Test("a word glued across two segments merges them and shows the merged hint")
    func mergeNotice() throws {
        model.transcript = Self.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let space = (text(controller) as NSString).range(of: " Thanks").location
        controller.textView.setSelectedRange(NSRange(location: space + 1, length: 0))
        controller.textView.deleteBackward(nil)
        let segments = try #require(model.transcript?.segments)
        #expect(segments.map(\.id) == [0, 2])
        #expect(segments[0].text == "Hello there.Thanks for coming.")
        let hint = controller.textView.subviews.compactMap { $0 as? NSTextField }.first
        #expect(hint?.stringValue == "Merged")
        #expect(undo.undoActionName == "Delete")
        undo.undo()
        #expect(model.transcript?.segments == Self.transcript().segments)
    }

    @Test("a segment whose text is all deleted goes, with its star")
    func emptiedSegment() async throws {
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let seeded = try await store.add(transcript: Self.transcript(), audioSource: nil, category: .transcription)
        model.loadEntry(seeded.id)
        for _ in 0..<3_000 where model.selectedEntryID != seeded.id || model.transcript == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.toggleSegmentFavorite(1)
        for _ in 0..<3_000 where !model.isSegmentFavorite(1) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let (controller, window) = editor()
        defer { window.close() }
        let run = (text(controller) as NSString).range(of: " Thanks for coming.")
        controller.textView.setSelectedRange(run)
        controller.textView.delete(nil)
        #expect(model.transcript?.segments.map(\.id) == [0, 2])
        for _ in 0..<3_000 where !model.favoriteSegmentIDs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.favoriteSegmentIDs.isEmpty)
        #expect(text(controller) == "Hello there.\nGlad to be here.\n")
        undo.undo()
        #expect(model.transcript?.segments.map(\.id) == [0, 1, 2])
        for _ in 0..<3_000 where model.favoriteSegmentIDs != [1] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.favoriteSegmentIDs == [1])
    }
}

@MainActor
@Suite("Transcript editor spelling")
struct TranscriptEditorSpellingTests {
    @Test("spell check starts off, is remembered once turned on, and never brings autocorrect or substitutions")
    func rememberedDefault() {
        let defaults = temporaryDefaults()
        let view = TranscriptEditorTextView.make(defaults: defaults)
        #expect(!view.isContinuousSpellCheckingEnabled)
        view.toggleContinuousSpellChecking(nil)
        #expect(view.isContinuousSpellCheckingEnabled)
        #expect(defaults.bool(forKey: TranscriptEditorTextView.spellCheckKey))
        let again = TranscriptEditorTextView.make(defaults: defaults)
        #expect(again.isContinuousSpellCheckingEnabled)
        let substitutions = [again.isAutomaticSpellingCorrectionEnabled, again.isAutomaticTextReplacementEnabled,
                             again.isAutomaticQuoteSubstitutionEnabled, again.isAutomaticDashSubstitutionEnabled]
        #expect(substitutions == [false, false, false, false])
        #expect(!again.responds(to: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:))))
        #expect(!again.responds(to: #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:))))
        again.toggleContinuousSpellChecking(nil)
        #expect(!defaults.bool(forKey: TranscriptEditorTextView.spellCheckKey))
    }

    @Test("Edit offers Check Spelling While Typing while the transcript is being edited, and the choice is kept")
    func editMenuOffersIt() {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("editor-spelling"))
        func titles() -> [String] {
            let menu = NSHostingMenu(rootView: EditCommands(model: model))
            menu.update()
            return menu.items.map(\.title)
        }
        #expect(!titles().contains("Check Spelling While Typing"))
        model.isEditingTranscriptText = true
        #expect(titles().contains("Check Spelling While Typing"))
        #expect(!model.transcriptChecksSpelling)
        model.transcriptChecksSpelling = true
        #expect(defaults.bool(forKey: TranscriptEditorTextView.spellCheckKey))
        #expect(TranscriptEditorTextView.make(defaults: defaults).isContinuousSpellCheckingEnabled)
    }
}
