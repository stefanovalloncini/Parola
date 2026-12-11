import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Selection kept across Paragraphs and Segments", .serialized)
struct LayoutSelectionTests {
    private struct Layouts: View {
        let model: AppModel

        var body: some View {
            switch model.settings.transcriptDisplayMode {
            case .segments: SegmentsScroll(host: .main(model))
            case .transcript: ContinuousTranscriptView(host: .main(model))
            }
        }
    }

    private func hosted(_ label: String, in layout: TranscriptDisplayMode) async throws -> (AppModel, HostedWindow) {
        let model = EntryWindowTestSupport.makeModel(label)
        let entry = try await EntryWindowTestSupport.seed(
            model, texts: ["alpha one", "beta two", "gamma three"], speakers: [nil, nil, nil], audio: nil
        )
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        model.showTranscriptLayout(layout)
        let hosted = HostedWindow(Layouts(model: model).environment(model), width: 700, height: 600)
        model.mainWindow = hosted.window
        let drawn = await waitUntil { !textViews(in: hosted.host).isEmpty }
        #expect(drawn)
        // A person reads before switching: the layout's own landing has run by then.
        try await Task.sleep(for: .milliseconds(300))
        return (model, hosted)
    }

    private func textViews(in view: NSView) -> [TranscriptNSTextView] {
        (view as? TranscriptNSTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    private func selectedTexts(in hosted: HostedWindow) -> [String] {
        textViews(in: hosted.host).compactMap(\.selectedText)
    }

    private func barWords(in hosted: HostedWindow) -> [String] {
        HostedAccessibility.elements(in: hosted.host).flatMap(\.words).filter { $0.hasSuffix(" selected") }
    }

    private func commandClick(_ window: NSWindow, at point: NSPoint) throws {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0
        ))
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    @Test("a segment picked in Segments is the selected text in Paragraphs after the switch")
    func pickedSegmentBecomesSelectedText() async throws {
        let (model, hosted) = try await hosted("layout-selection-to-paragraphs", in: .segments)
        defer { hosted.close() }
        let second = try #require(textViews(in: hosted.host).first { $0.string == "beta two" })
        try commandClick(hosted.window, at: second.convert(NSPoint(x: 4, y: 4), to: nil))
        let picked = await waitUntil { barWords(in: hosted) == ["1 selected"] }
        #expect(picked, "\(barWords(in: hosted))")

        model.showTranscriptLayout(.transcript)
        let selected = await waitUntil { selectedTexts(in: hosted) == ["beta two"] }
        #expect(selected, "\(selectedTexts(in: hosted))")
    }

    @Test("text selected in Paragraphs comes back as its segments picked in Segments")
    func selectedTextBecomesPickedSegments() async throws {
        let (model, hosted) = try await hosted("layout-selection-to-segments", in: .transcript)
        defer { hosted.close() }
        let paragraph = try #require(textViews(in: hosted.host).first { $0.string.contains("beta two") })
        #expect(hosted.window.makeFirstResponder(paragraph))
        paragraph.setSelectedRange((paragraph.string as NSString).range(of: "two gamma"))

        model.showTranscriptLayout(.segments)
        let picked = await waitUntil { barWords(in: hosted) == ["2 selected"] }
        #expect(picked, "\(barWords(in: hosted))")
    }

    @Test("the segments a selection covers are the ones with a letter of theirs in it")
    func selectionCoversSegmentsWithText() {
        let view = TranscriptNSTextView.make()
        var text = AttributedString()
        for (id, piece) in ["alpha one", " beta two", " gamma three"].enumerated() {
            var run = AttributedString(piece)
            run.link = URL(string: "parola-seek://\(id)")
            text.append(run)
        }
        view.show(text, style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .primary))
        let string = view.string as NSString
        view.setSelectedRange(string.range(of: "one "))
        #expect(view.selectedSegmentIDs == [0])
        view.setSelectedRange(string.range(of: "two gamma"))
        #expect(view.selectedSegmentIDs == [1, 2])
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.selectedSegmentIDs.isEmpty)
    }
}
