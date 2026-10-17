import AppKit
import Foundation
import ParolaCore
import SwiftUI
import Testing
@testable import Parola

@MainActor
@Suite("Toolbar resize sweep", .serialized)
struct ToolbarSweepTests {
    static let names = [
        "ContentToolbar", "TranscriptLeadingItems", "TranscriptActionItems", "TranscriptPanePicker",
        "RecordControl", "NowReadingControl", "ToolbarFitProbe",
    ]

    /// 920 to 1720 and back in 10 pt steps, with a run loop turn at each.
    static func widths() -> [CGFloat] {
        let up = Array(stride(from: 920, through: 1720, by: 10)).map(CGFloat.init)
        return up + up.reversed().dropFirst()
    }

    static func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @Test("a sweep through every width runs each toolbar item about once per tier change")
    func sweep() async throws {
        let model = EntryWindowTestSupport.makeModel("toolbar-sweep")
        let entry = try await EntryWindowTestSupport.seed(model, texts: ["One two three four."], speakers: [nil], audio: nil)
        model.loadEntry(entry.id)
        await waitUntil { model.hasTranscript && model.transcriptToolbarShows }
        let hosted = HostedWindow(ContentView().environment(model), width: 920, height: 720, toolbar: true)
        defer { hosted.close() }
        for _ in 0..<10 { Self.pump(0.05) }

        BodyProbe.reset(for: model)
        var tier = model.toolbarFit.tier
        var tierChanges = 0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for width in Self.widths() {
                hosted.window.setContentSize(NSSize(width: width, height: 720))
                hosted.host.layoutSubtreeIfNeeded()
                Self.pump(0.02)
                if model.toolbarFit.tier != tier {
                    tier = model.toolbarFit.tier
                    tierChanges += 1
                }
            }
        }
        let counts = BodyProbe.counts(for: model)
        let line = Self.names.map { "\($0)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        print("TOOLBAR_SWEEP steps=\(Self.widths().count) tierChanges=\(tierChanges) ms=\(elapsed.components.attoseconds / 1_000_000_000_000_000 + elapsed.components.seconds * 1000) \(line)")
        #expect(tierChanges > 0)
        #expect(counts["ToolbarFitProbe", default: 0] <= tierChanges + 6, "\(line)")
        #expect(counts["TranscriptActionItems", default: 0] <= 3 * tierChanges + 6, "\(line)")
    }
}
