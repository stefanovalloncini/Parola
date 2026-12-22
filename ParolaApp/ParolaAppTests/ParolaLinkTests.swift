import AVFoundation
import Foundation
import ParolaCore
import ParolaTestSupport
import Testing
@testable import Parola

@Suite("parola:// links")
struct ParolaLinkTests {
    private func parse(_ text: String) -> ParolaLink? {
        URL(string: text).flatMap { ParolaLink(url: $0, scheme: "parola") }
    }

    @Test("each route reads its own parameters and ignores the rest")
    func routes() {
        #expect(parse("parola://search?q=budget%20review&x=1") == .search(query: "budget review"))
        #expect(parse("parola://search") == .search(query: nil))
        #expect(parse("parola://settings?pane=dictation") == .settings(pane: "dictation"))
        #expect(parse("parola://settings") == .settings(pane: nil))
        #expect(parse("parola://record?title=Standup%20notes") == .record(title: "Standup notes"))
        #expect(parse("parola://record?title=%20") == .record(title: nil))
        #expect(parse("parola://meeting?title=Weekly") == .meeting(title: "Weekly"))
        #expect(parse("parola://open?entry=a1&tab=summary") == .open(entry: "a1", seconds: nil, tab: .summary))
        #expect(parse("parola://open?entry=a1&tab=summary&t=12") == .open(entry: "a1", seconds: 12, tab: nil))
        #expect(parse("parola://open?entry=a1&tab=nope") == .open(entry: "a1", seconds: nil, tab: nil))
        #expect(parse("parola://open") == nil)
        #expect(parse("parola://elsewhere?entry=a1") == nil)
        #expect(parse("other://record") == nil)
    }

    @Test("a link to a transcript in Recently Deleted leaves the open one's player and pane alone", .timeLimit(.minutes(1)))
    @MainActor
    func linkToADeletedTranscript() async throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("link-deleted"))
        func entry(_ text: String) async throws -> LibraryEntry {
            let segments = [TranscriptSegment(id: 0, start: 0, end: 60, text: text)]
            return try await model.library.add(transcript: Transcript(segments: segments, language: "en", modelName: "stub"), audioSource: nil)
        }
        let deleted = try await entry("deleted")
        let open = try await entry("open")
        try await model.library.delete(deleted.id)
        try await model.openEntry(open.id)
        model.player = AVPlayer()
        model.playback.durationSeconds = 60

        for query in ["t=5", "tab=notes"] {
            handleParolaOpen(try #require(URL(string: "\(AppVariant.current.urlScheme)://open?entry=\(deleted.id)&\(query)")), model: model)
            let refused = await waitUntil { if case .failed = model.phase { true } else { false } }
            #expect(refused)
            await settle(for: .milliseconds(700))
            #expect(model.selectedEntryID == open.id)
            #expect(model.playback.currentTime == 0)
            #expect(model.transcriptPaneMode == .transcript)
            model.phase = .ready
        }
    }
}
