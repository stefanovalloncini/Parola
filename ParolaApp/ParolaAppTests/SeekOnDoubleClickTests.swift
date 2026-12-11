import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Seek on double-click", .serialized)
struct SeekOnDoubleClickTests {
    private func mainModel(_ label: String) async throws -> AppModel {
        let model = EntryWindowTestSupport.makeModel(label)
        let entry = try await EntryWindowTestSupport.seed(model, texts: ["alpha one", "beta two"], speakers: [nil, nil], audio: nil)
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        return model
    }

    private func textViews(in view: NSView) -> [TranscriptNSTextView] {
        (view as? TranscriptNSTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    private func click(_ window: NSWindow, count: Int, at point: NSPoint) throws {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: count, pressure: 0
        ))
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    private func clickTwiceOnFirstText(of view: some View, model: AppModel) async throws -> (single: Int?, double: Int?) {
        let hosted = HostedWindow(view.environment(model), width: 700, height: 500)
        defer { hosted.close() }
        let drawn = await waitUntil { !textViews(in: hosted.host).isEmpty }
        #expect(drawn)
        let text = try #require(textViews(in: hosted.host).first { $0.string.hasPrefix("alpha one") })
        let point = text.convert(NSPoint(x: 4, y: 4), to: nil)
        try click(hosted.window, count: 1, at: point)
        let single = model.playback.currentSegmentID
        try click(hosted.window, count: 2, at: point)
        return (single, model.playback.currentSegmentID)
    }

    @Test("Segments: with the setting on, a click on a card's text plays nothing and a double click plays that segment")
    func segmentsSeekOnDoubleClick() async throws {
        let model = try await mainModel("double-click-segments")
        model.settings.seeksOnDoubleClick = true
        let result = try await clickTwiceOnFirstText(of: SegmentsScroll(host: .main(model)), model: model)
        #expect(result.single == nil)
        #expect(result.double == 0)
    }

    @Test("Paragraphs: with the setting on, a click on a word plays nothing and a double click plays its segment")
    func paragraphsSeekOnDoubleClick() async throws {
        let model = try await mainModel("double-click-paragraphs")
        model.settings.seeksOnDoubleClick = true
        let result = try await clickTwiceOnFirstText(of: ContinuousTranscriptView(host: .main(model)), model: model)
        #expect(result.single == nil)
        #expect(result.double == 0)
    }

    @Test("with the setting off, as before, a single click plays")
    func singleClickByDefault() async throws {
        let model = try await mainModel("double-click-default")
        #expect(!model.settings.seeksOnDoubleClick)
        let result = try await clickTwiceOnFirstText(of: ContinuousTranscriptView(host: .main(model)), model: model)
        #expect(result.single == 0)
    }

    @Test("the switch sits in General, right under the word highlight")
    func switchInGeneral() {
        let model = EntryWindowTestSupport.makeModel("double-click-general")
        let hosted = HostedWindow(GeneralPane().environment(model), width: 760, height: 2000)
        defer { hosted.close() }
        let names = HostedAccessibility.elements(in: hosted.host)
            .filter { $0.role == NSAccessibility.Role.checkBox.rawValue }
            .compactMap(\.name)
        let highlight = names.firstIndex(of: "Highlight the word being spoken")
        #expect(highlight != nil, "\(names)")
        guard let highlight, highlight + 1 < names.count else { return }
        #expect(names[highlight + 1] == "Double-click a word to play from it", "\(names)")
    }
}
