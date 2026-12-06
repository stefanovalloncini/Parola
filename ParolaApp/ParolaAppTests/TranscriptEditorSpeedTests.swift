import AppKit
import ParolaCore
import ParolaTestSupport
import Testing
@testable import Parola

@MainActor
@Suite("Transcript editor speed", .serialized)
struct TranscriptEditorSpeedTests {
    let model: AppModel
    let undo = UndoManager()

    init() {
        model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("editor-speed"))
        undo.groupsByEvent = false
        model.undoManager = undo
    }

    nonisolated static let vocabulary = ["the", "river", "moves", "every", "year", "and", "we", "talk", "about", "delta", "water", "town"]

    nonisolated static func twoHours(count: Int = 2_500) -> [TranscriptSegment] {
        let segments = (0..<count).map { id in
            let start = Double(id) * 2.88
            let tokens = (0..<10).map { vocabulary[(id * 7 + $0 * 5) % vocabulary.count] }
            let text = tokens.joined(separator: " ").capitalized(with: nil) + "."
            let speaker = (id / 6).isMultiple(of: 2) ? "Ann" : "Bo"
            let words = text.split(separator: " ").enumerated().map { index, token in
                WordTiming(id: "\(id)-\(index)", word: String(token), start: start + Double(index) * 0.28,
                           end: start + Double(index) * 0.28 + 0.25, probability: 0.9, speaker: speaker)
            }
            return TranscriptSegment(id: id, start: start, end: start + 2.8, text: text, speaker: speaker, words: words)
        }
        return segments
    }

    private func source() -> TranscriptEditorSource {
        TranscriptEditorSource(
            entryID: model.selectedEntryID, version: model.transcriptVersion, segments: model.transcript?.segments ?? [],
            options: TranscriptParagraphBuilder.Options(showsSpeakers: true), openings: [:]
        )
    }

    private func update(_ controller: TranscriptEditorController, find: TranscriptEditorFindInputs = .init()) {
        controller.update(
            source: source(), style: TranscriptEditorRenderTests.style(),
            decor: TranscriptEditorRenderTests.decor(favorites: [], chapters: []), current: nil, find: find
        )
    }

    private func editor() async throws -> (TranscriptEditorController, NSWindow, Duration) {
        let controller = TranscriptEditorController(defaults: model.defaults)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = controller.scrollView
        let model = model
        controller.commit = { change in
            model.commitTranscriptText(
                entryID: change.entryID, runs: change.runs, layout: change.layout, actionName: change.actionName,
                basis: change.basis, resume: change.resume
            )
        }
        let clock = ContinuousClock()
        let started = clock.now
        update(controller)
        for _ in 0..<5_000 where controller.paragraphs.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        controller.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let built = clock.now - started
        try #require(!controller.paragraphs.isEmpty)
        return (controller, window, built)
    }

    private func typeAndCommit(_ controller: TranscriptEditorController, at location: Int) -> Duration {
        let clock = ContinuousClock()
        return clock.measure {
            controller.textView.setSelectedRange(NSRange(location: location, length: 0))
            controller.textView.insertText("new ", replacementRange: controller.textView.selectedRange())
            controller.endBurst(.idle)
            update(controller)
            controller.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }

    private static func ms(_ duration: Duration) -> String {
        String(format: "%.2f ms", Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1_000)
    }

    @Test("a two-hour transcript: build, typing commit, undo patch and Find pass")
    func measure() async throws {
        model.transcript = Transcript(segments: Self.twoHours(), language: "en", modelName: "stub")
        let (controller, window, built) = try await editor()
        defer { window.close() }
        let text = try #require(controller.storage?.string as NSString?)
        let middle = text.range(of: " ", options: [], range: NSRange(location: text.length / 2, length: 200)).location + 1
        _ = typeAndCommit(controller, at: 10)
        let typing = (0..<5).map { _ in typeAndCommit(controller, at: middle) }.min() ?? .zero
        #expect(undo.undoActionName == "Typing")

        let clock = ContinuousClock()
        let typed = controller.storage?.length
        controller.textView.scrollRangeToVisible(NSRange(location: middle, length: 0))
        let origin = controller.scrollView.contentView.bounds.origin
        let undoStarted = clock.now
        undo.undo()
        update(controller)
        for _ in 0..<5_000 where controller.storage?.length == typed {
            try await Task.sleep(for: .milliseconds(1))
        }
        controller.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let undone = clock.now - undoStarted
        #expect(controller.storage?.length != typed)
        let restored = (controller.storage?.string ?? "") as NSString
        #expect(controller.textView.selectedRange() == NSRange(location: restored.paragraphRange(for: NSRange(location: middle, length: 0)).location, length: 0))
        #expect(controller.scrollView.contentView.bounds.origin == origin)
        #expect(origin.y > 0)
        let segments = model.transcript?.segments ?? []
        let matches = segments.compactMap { segment -> TranscriptMatch? in
            let range = (segment.text as NSString).range(of: "the", options: .caseInsensitive)
            return range.location == NSNotFound ? nil : TranscriptMatch(segmentID: segment.id, range: range.location..<NSMaxRange(range))
        }
        let find = clock.measure {
            update(controller, find: TranscriptEditorFindInputs(matches: matches, currentID: matches[matches.count - 2].id))
        }
        let next = clock.measure {
            update(controller, find: TranscriptEditorFindInputs(matches: matches, currentID: matches[matches.count - 1].id))
        }
        let last = try #require(controller.segmentRange(matches[matches.count - 1].segmentID).flatMap { controller.lineRect(at: $0.location + 1) })
        #expect(controller.scrollView.contentView.documentVisibleRect.contains(CGPoint(x: last.midX, y: last.midY)))
        print("""
        editor speed, \(segments.count) segments, \(text.length) characters, \(matches.count) matches:
          storage build \(Self.ms(built))
          typing commit \(Self.ms(typing))
          undo patch \(Self.ms(undone))
          find pass \(Self.ms(find)), next match \(Self.ms(next))
        """)
    }

    @Test("a typing commit in a two-hour transcript stays under 60 ms")
    func typingCommitBound() async throws {
        model.transcript = Transcript(segments: Self.twoHours(), language: "en", modelName: "stub")
        let (controller, window, _) = try await editor()
        defer { window.close() }
        let text = try #require(controller.storage?.string as NSString?)
        let middle = text.range(of: " ", options: [], range: NSRange(location: text.length / 2, length: 200)).location + 1
        _ = typeAndCommit(controller, at: middle)
        let best = (0..<3).map { _ in typeAndCommit(controller, at: middle) }.min() ?? .zero
        #expect(best < .milliseconds(60))
    }
}
