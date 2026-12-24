import AppKit
import ParolaCore
import ParolaTestSupport
import SwiftUI
import Testing
@testable import Parola

@MainActor
@Suite("Transcript editor live changes", .serialized)
struct TranscriptEditorLiveTests {
    let model: AppModel
    let undo = UndoManager()

    init() {
        model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("editor-live"))
        undo.groupsByEvent = false
        model.undoManager = undo
    }

    private func editor() -> (TranscriptEditorController, NSWindow) {
        let controller = TranscriptEditorController(defaults: model.defaults)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = controller.scrollView
        let model = model
        controller.commit = { change in
            model.commitTranscriptText(
                entryID: change.entryID, runs: change.runs, layout: change.layout, actionName: change.actionName,
                basis: change.basis, resume: change.resume
            )
        }
        update(controller)
        return (controller, window)
    }

    private func update(
        _ controller: TranscriptEditorController, style: TranscriptEditorStyle = TranscriptEditorRenderTests.style(),
        current: TranscriptSegment.ID? = nil, follows: Bool = false
    ) {
        controller.update(
            source: TranscriptEditorSource(
                entryID: model.selectedEntryID, version: model.transcriptVersion, segments: model.transcript?.segments ?? [],
                options: TranscriptParagraphBuilder.Options(showsSpeakers: true), openings: [:]
            ),
            style: style, decor: TranscriptEditorRenderTests.decor(favorites: [], chapters: []), current: current, follows: follows
        )
    }

    private func text(_ controller: TranscriptEditorController) -> NSString { (controller.storage?.string ?? "") as NSString }

    @Test("a speaker change patches the headings only and keeps the selection")
    func speakerChangeKeepsSelection() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let before = text(controller) as String
        let selection = text(controller).range(of: "be here")
        controller.textView.setSelectedRange(selection)
        model.assignSpeaker("Cy", toSegmentIDs: [2])
        update(controller)
        #expect(text(controller) as String == before)
        #expect(controller.textView.selectedRange() == selection)
        #expect(controller.paragraphs.map(\.speaker) == ["Ann", "Cy"])
        #expect(controller.storage?.attribute(.parolaSpeaker, at: selection.location, effectiveRange: nil) as? String == "Cy")
    }

    @Test("a speaker change that moves a paragraph end keeps the caret on the same word")
    func speakerChangeMovesBreak() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "lad to").location, length: 4))
        model.assignSpeaker("Bo", toSegmentIDs: [1])
        update(controller)
        #expect(text(controller) as String == "Hello there.\nThanks for coming. Glad to be here.\n")
        #expect(controller.textView.selectedRange() == NSRange(location: text(controller).range(of: "lad to").location, length: 4))
    }

    @Test("a translation landing leaves the editor and its open typing alone")
    func translationLanding() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let at = text(controller).range(of: "coming").location
        controller.textView.setSelectedRange(NSRange(location: at, length: 0))
        controller.textView.insertText("all ", replacementRange: controller.textView.selectedRange())
        let typed = text(controller) as String
        var translated = try #require(model.transcript)
        translated.showTranslation(TranscriptTranslation(targetLanguage: "it", segments: [0: "Ciao."], createdAt: Date(), provider: "stub"))
        model.transcript = translated
        update(controller)
        #expect(text(controller) as String == typed)
        #expect(controller.textView.burstIsOpen())
        #expect(model.transcript?.segments[1].text == "Thanks for coming.")
        #expect(controller.textView.selectedRange() == NSRange(location: at + 4, length: 0))
    }

    @Test("Select All and Delete leave one empty paragraph, and what is typed there becomes a segment over the old span")
    func emptiedTranscript() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.selectAll(nil)
        controller.textView.delete(nil)
        let blank = try #require(model.transcript?.segments)
        #expect(blank.count == 1)
        #expect(blank.first?.text == "")
        #expect(blank.first?.start == 0)
        #expect(blank.first?.end == TranscriptEditorCommitTests.transcript().segments.last?.end)
        #expect(text(controller) as String == "\n")
        update(controller)
        controller.textView.setSelectedRange(NSRange(location: 0, length: 0))
        controller.textView.insertText("Fresh start.", replacementRange: controller.textView.selectedRange())
        controller.endBurst(.idle)
        #expect(model.transcript?.segments.map(\.text) == ["Fresh start."])
        #expect(model.transcript?.segments.first?.id == blank.first?.id)
        #expect(text(controller) as String == "Fresh start.\n")
        undo.undo()
        undo.undo()
        #expect(model.transcript?.segments == TranscriptEditorCommitTests.transcript().segments)
    }

    @Test("a text size change while typing commits the typing and restyles every paragraph")
    func restyleDuringTyping() async throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "coming").location, length: 0))
        controller.textView.insertText("all ", replacementRange: controller.textView.selectedRange())
        var larger = TranscriptEditorRenderTests.style()
        larger.font = .systemFont(ofSize: 24)
        update(controller, style: larger)
        for _ in 0..<200 where model.transcript?.segments[1].text != "Thanks for all coming." {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.transcript?.segments[1].text == "Thanks for all coming.")
        update(controller, style: larger)
        let storage = try #require(controller.storage)
        var sizes = Set<CGFloat>()
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let font = value as? NSFont { sizes.insert(font.pointSize) }
        }
        #expect(sizes == [24])
    }

    @Test("the editor follows playback when it may, and never while typing is open")
    func followsPlayback() throws {
        model.transcript = Transcript(segments: TranscriptEditorSpeedTests.twoHours(count: 150), language: "en", modelName: "stub")
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        update(controller, current: 140, follows: false)
        #expect(controller.scrollView.contentView.bounds.origin.y == 0)
        controller.textView.setSelectedRange(NSRange(location: 5, length: 0))
        controller.textView.insertText("x", replacementRange: controller.textView.selectedRange())
        update(controller, current: 141, follows: true)
        #expect(controller.scrollView.contentView.bounds.origin.y == 0)
        controller.endBurst(.idle)
        update(controller, current: 142, follows: true)
        let visible = controller.scrollView.contentView.documentVisibleRect
        let line = try #require(controller.segmentRange(142).flatMap { controller.lineRect(at: $0.location + 1) })
        #expect(visible.minY > 0)
        #expect(visible.contains(CGPoint(x: line.midX, y: line.midY)))
    }

    @Test("turning the hidden default on or off reaches a running model")
    func liveDefault() async throws {
        #expect(!model.transcriptEditorEnabled)
        model.defaults.set(true, forKey: AppModel.transcriptEditorEnabledKey)
        for _ in 0..<200 where !model.transcriptEditorEnabled { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.transcriptEditorEnabled)
        model.isEditingTranscriptText = true
        model.defaults.set(false, forKey: AppModel.transcriptEditorEnabledKey)
        for _ in 0..<200 where model.transcriptEditorEnabled { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.transcriptEditorEnabled)
        #expect(!model.isEditingTranscriptText)
    }

    private func type(_ string: String, in controller: TranscriptEditorController) {
        controller.textView.insertText(string, replacementRange: controller.textView.selectedRange())
    }

    @Test("a pause after a space keeps the space, so the next word doesn't grow onto its neighbor", arguments: ["Glad to", "coming.", "Glad to be here."])
    func pauseAfterASpace(_ before: String) throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let wanted = text(controller).replacingOccurrences(of: before, with: before + " so far")
        controller.textView.setSelectedRange(NSRange(location: NSMaxRange(text(controller).range(of: before)), length: 0))
        type(" ", in: controller)
        controller.endBurst(.idle)
        update(controller)
        type("so", in: controller)
        controller.endBurst(.idle)
        update(controller)
        type(" ", in: controller)
        controller.endBurst(.idle)
        update(controller)
        type("far", in: controller)
        controller.endBurst(.leftEditing)
        #expect(text(controller) as String == wanted)
        #expect(model.transcript?.segments.map(\.text).joined(separator: " ").contains(before + " so far") == true)
    }

    @Test("typing without a pause is kept every ten seconds")
    func longBurst() async throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        var now: TimeInterval = 100
        controller.now = { now }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "coming").location, length: 0))
        type("a", in: controller)
        #expect(model.transcript?.segments[1].text == "Thanks for coming.")
        now += TranscriptEditorBurst.longest
        type("ll", in: controller)
        type(" ", in: controller)
        #expect(await waitUntil { model.transcript?.segments[1].text == "Thanks for all coming." })
    }

    @Test("a menu item sees the words typed just before it")
    func menuSeesTheWords() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "coming").location, length: 0))
        type("all ", in: controller)
        NotificationCenter.default.post(name: NSMenu.willSendActionNotification, object: NSMenu())
        #expect(model.transcript?.segments[1].text == "Thanks for all coming.")
    }

    @Test("a speaker who changes while somebody types stays changed, and the words land")
    func speakerChangesWhileTyping() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "be here").location, length: 0))
        type("really ", in: controller)
        model.assignSpeaker("Cy", toSegmentIDs: [2])
        controller.endBurst(.idle)
        #expect(model.transcript?.segments[2].text == "Glad to really be here.")
        #expect(model.transcript?.segments[2].speaker == "Cy")
    }

    @Test("words typed on a transcript that was replaced don't go into the new one, and Parola says so")
    func replacedWhileTyping() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "be here").location, length: 0))
        type("really ", in: controller)
        var other = TranscriptEditorCommitTests.transcript()
        other.segments[2].text = "Something else."
        model.transcript = other
        controller.endBurst(.idle)
        #expect(model.transcript?.segments == other.segments)
        #expect(model.exportNotice?.tone == .failure)
        update(controller)
        #expect(text(controller).contains("Something else."))
    }

    @Test("Return and Backspace from the key bindings split and join as the menu commands do")
    func keyBindings() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "coming").location, length: 0))
        controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(text(controller) as String == "Hello there. Thanks for\ncoming.\nGlad to be here.\n")
        #expect(undo.undoActionName == "Split Paragraph")
        controller.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(text(controller) as String == "Hello there. Thanks for coming.\nGlad to be here.\n")
        #expect(undo.undoActionName == "Join Paragraphs")
        #expect(model.transcript?.segments.map(\.text) == ["Hello there.", "Thanks for", "coming.", "Glad to be here."])
    }

    @Test("marked text from an input method keeps the typing open until it is confirmed")
    func markedText() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let at = text(controller).range(of: "coming").location
        controller.textView.setSelectedRange(NSRange(location: at, length: 0))
        controller.textView.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.endBurst(.idle)
        #expect(controller.textView.hasMarkedText())
        #expect(model.transcript?.segments[1].text == "Thanks for coming.")
        controller.textView.insertText("か ", replacementRange: controller.textView.markedRange())
        controller.endBurst(.idle)
        #expect(!controller.textView.hasMarkedText())
        #expect(model.transcript?.segments[1].text == "Thanks for か coming.")
    }

    @Test("while typing is open the Edit menu reads Undo Typing and Redo is off")
    func undoMenuTitles() throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        let source = UndoSource(undo: undo)
        window.delegate = source
        controller.textView.setSelectedRange(NSRange(location: 5, length: 0))
        controller.textView.insertText("x", replacementRange: controller.textView.selectedRange())
        let undoItem = NSMenuItem(title: "Undo", action: #selector(TranscriptEditorTextView.undo(_:)), keyEquivalent: "")
        let redoItem = NSMenuItem(title: "Redo", action: #selector(TranscriptEditorTextView.redo(_:)), keyEquivalent: "")
        #expect(controller.textView.validateUserInterfaceItem(undoItem))
        #expect(undoItem.title == "Undo Typing")
        #expect(!controller.textView.validateUserInterfaceItem(redoItem))
    }

    @Test("typing commits by itself a quiet second after the last key")
    func idleCommit() async throws {
        model.transcript = TranscriptEditorCommitTests.transcript()
        let (controller, window) = editor()
        defer { window.close() }
        controller.textView.setSelectedRange(NSRange(location: text(controller).range(of: "coming").location, length: 0))
        controller.textView.insertText("all ", replacementRange: controller.textView.selectedRange())
        for _ in 0..<300 where model.transcript?.segments[1].text == "Thanks for coming." {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.transcript?.segments[1].text == "Thanks for all coming.")
    }
}

@MainActor
@Suite("Transcript editor accessibility", .serialized)
struct TranscriptEditorAccessibilityTests {
    @Test("the Speaker turns rotor lists each heading with its name and time, and searches both ways and by name")
    func rotor() throws {
        let (controller, window) = TranscriptEditorRenderTests.controller()
        defer { window.close() }
        let turns = controller.turns()
        #expect(turns.map(\.label) == ["Ann, 00:00", "Bo, 00:04", "Ann, 01:00", "Bo, 01:03"])
        let rotor = try #require(controller.textView.accessibilityCustomRotors().first)
        #expect(rotor.label == "Speaker turns")
        let search = NSAccessibilityCustomRotor.SearchParameters()
        search.searchDirection = .next
        controller.textView.setSelectedRange(NSRange(location: turns[1].range.location + 2, length: 0))
        let next = try #require(controller.textView.rotor(rotor, resultFor: search))
        #expect(next.targetRange == turns[2].range)
        #expect(next.customLabel == "Ann, 01:00")
        search.searchDirection = .previous
        #expect(controller.textView.rotor(rotor, resultFor: search)?.targetRange == turns[1].range)
        search.searchDirection = .next
        search.filterString = "bo"
        #expect(controller.textView.rotor(rotor, resultFor: search)?.targetRange == turns[3].range)
    }

    @Test("moving the caret into another turn says its speaker once")
    func announcesTurn() throws {
        let (controller, window) = TranscriptEditorRenderTests.controller()
        defer { window.close() }
        var said: [String] = []
        controller.announce = { said.append($0) }
        let text = (controller.storage?.string ?? "") as NSString
        controller.textView.setSelectedRange(NSRange(location: 3, length: 0))
        controller.textView.setSelectedRange(NSRange(location: 6, length: 0))
        controller.textView.setSelectedRange(NSRange(location: text.range(of: "Thanks").location, length: 0))
        controller.textView.setSelectedRange(NSRange(location: text.range(of: "having").location, length: 0))
        controller.textView.setSelectedRange(NSRange(location: text.range(of: "delta").location, length: 0))
        #expect(said == ["Bo", "Ann"])
    }

    @Test("VoiceOver gets the menu's actions at the caret, Assign Speaker among them, and hears approximate timing")
    func actionsAndAnnotation() throws {
        let (controller, window) = TranscriptEditorRenderTests.controller()
        defer { window.close() }
        var asked: Set<TranscriptSegment.ID> = []
        controller.textView.handlers.menu = { _, id, ids in
            asked = ids
            return [[MenuActionItem(id: "play", title: Text("Play from Here"), isEnabled: { id != nil })],
                    [MenuActionItem(id: "assignSpeaker", title: Text("Assign Speaker"), submenu: AnyView(Button("Ann") {}))]]
        }
        let text = (controller.storage?.string ?? "") as NSString
        controller.textView.setSelectedRange(NSRange(location: text.range(of: "having").location, length: 0))
        #expect(controller.textView.accessibilityCustomActions()?.map(\.name) == ["Play from Here", "Assign Speaker"])
        #expect(asked == [2])
        let year = text.range(of: "every year.")
        let read = try #require(controller.textView.accessibilityAttributedString(for: NSRange(location: year.location - 6, length: 17)))
        var notes: [NSRange] = []
        read.enumerateAttribute(.accessibilityAnnotationTextAttribute, in: NSRange(location: 0, length: read.length)) { value, range, _ in
            if value != nil { notes.append(range) }
        }
        #expect(notes == [NSRange(location: 6, length: 11)])
        #expect(controller.textView.writingToolsBehavior == .limited)
    }
}

private final class UndoSource: NSObject, NSWindowDelegate {
    let undo: UndoManager

    init(undo: UndoManager) {
        self.undo = undo
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undo }
}
