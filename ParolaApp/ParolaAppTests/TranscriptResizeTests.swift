import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Transcript pane resize", .serialized)
struct TranscriptResizeTests {
    @Test("resizing a wide window redraws neither the transcript pane nor its media bar, with a video above the band")
    func resizeRedrawsNeitherPaneNorMediaBar() async throws {
        let audio = try tempWAV("resize-breadth")
        defer { try? FileManager.default.removeItem(at: audio) }
        let model = EntryWindowTestSupport.makeModel("resize-breadth")
        let entry = try await EntryWindowTestSupport.seed(
            model, texts: ["One two three four.", "Five six seven eight."], speakers: [nil, nil], audio: audio
        )
        model.loadEntry(entry.id)
        await waitUntil { model.hasTranscript && model.player != nil && model.transcriptToolbarShows }
        let hosted = HostedWindow(ContentView().environment(model), width: 1500, height: 820, toolbar: true)
        defer { hosted.close() }
        model.hasVideo = true
        for _ in 0..<6 { ToolbarSweepTests.pump(0.05) }

        BodyProbe.reset(for: model)
        let steps = stride(from: 820, through: 700, by: -10).map { NSSize(width: 1500, height: CGFloat($0)) }
            + stride(from: 1490, through: 1400, by: -10).map { NSSize(width: CGFloat($0), height: 700) }
        for size in steps {
            hosted.window.setContentSize(size)
            hosted.host.layoutSubtreeIfNeeded()
            ToolbarSweepTests.pump(0.02)
        }
        let counts = BodyProbe.counts(for: model)
        #expect(model.hasVideo)
        #expect(counts["TranscriptPane", default: 0] == 0, "\(counts)")
        #expect(counts["MediaBar", default: 0] == 0, "\(counts)")
    }
}
