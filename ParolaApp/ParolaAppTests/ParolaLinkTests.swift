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

@MainActor
@Suite("Link consent")
struct LinkConsentTests {
    @Test("Allow on a dictate link starts nothing, the next one starts, and the bridge still has to ask")
    func dictateOnlyAsks() throws {
        let consent = AutomationConsent(isEnforced: true, clock: ContinuousClock())
        var asked: [AutomationConsent.Reason] = []
        consent.asker = { reason, _ in
            asked.append(reason)
            return {}
        }
        let link = try #require(URL(string: "parola://dictate"))
        var starts = 0

        consent.links.authorise(.dictate, at: link) { starts += 1 }
        #expect(asked == [.link(.dictate)])
        #expect(consent.links.answerOpenQuestion(.allow))
        #expect(starts == 0)

        consent.links.authorise(.dictate, at: link) { starts += 1 }
        #expect(starts == 1)
        #expect(asked.count == 1)
        #expect(consent.state == .askFirst)
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Links that record ask first", .serialized)
    struct RecordLinkConsentTests {
        private func link(_ rest: String) throws -> URL {
            try #require(URL(string: "\(AppVariant.current.urlScheme)://\(rest)"))
        }

        private func makeAskingModel(_ label: String) async throws -> AppModel {
            let model = makeRecordingModel(label, asksConsent: true)
            let folder = model.library.libraryURL.appendingPathComponent("fixtures", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fixture = try makeTakeWAV("link", in: folder, prefix: "parola-test")
            await MockAudioSourceRegistry.shared.install(kind: .mic, fixtureURL: fixture)
            model.settings.useStreaming = false
            return model
        }

        @Test("a record link starts nothing until the answer is Allow, then the take it asked for, with its title")
        func waitsForAllow() async throws {
            try await withMocksCleared(.audioSource) {
                let model = try await makeAskingModel("link-allow")
                var asked: [AutomationConsent.Reason] = []
                model.automationConsent.asker = { reason, _ in
                    asked.append(reason)
                    return {}
                }

                handleParolaOpen(try link("record?title=Standup%20notes"), model: model)
                await settle()
                #expect(asked == [.link(.record)])
                #expect(!model.recordingActive)

                #expect(model.automationConsent.links.answerOpenQuestion(.allow))
                let capturing = await waitUntil { model.recording?.state == .recording }
                #expect(capturing)
                #expect(model.recording?.source == .microphone)
                #expect(model.recording?.title == "Standup notes")
                await model.discardTake()
            }
        }

        @Test("Don't Allow starts nothing, and neither does the next link")
        func denyStartsNothing() async throws {
            try await withMocksCleared(.audioSource) {
                let model = try await makeAskingModel("link-deny")
                var asked: [AutomationConsent.Reason] = []
                model.automationConsent.asker = { reason, _ in
                    asked.append(reason)
                    return {}
                }

                handleParolaOpen(try link("record"), model: model)
                #expect(model.automationConsent.links.answerOpenQuestion(.deny))
                handleParolaOpen(try link("record"), model: model)
                handleParolaOpen(try link("meeting"), model: model)
                await settle()

                #expect(asked == [.link(.record)])
                #expect(!model.recordingActive)
            }
        }

        @Test("the Record widget's link starts without a question, and one with a made-up key asks")
        func widgetNeverAsks() async throws {
            try await withMocksCleared(.audioSource) {
                let model = try await makeAskingModel("link-widget")
                var asked: [AutomationConsent.Reason] = []
                model.automationConsent.asker = { reason, _ in
                    asked.append(reason)
                    return {}
                }
                model.automationConsent.links.widgetLinkKey = { "widget" }
                let scheme = AppVariant.current.urlScheme

                handleParolaOpen(DesktopWidgetLink.record(scheme: scheme, key: "guess"), model: model)
                #expect(asked == [.link(.record)])
                #expect(model.automationConsent.links.answerOpenQuestion(.deny))
                #expect(!model.recordingActive)

                handleParolaOpen(DesktopWidgetLink.record(scheme: scheme, key: "widget"), model: model)
                let capturing = await waitUntil { model.recording?.state == .recording }
                #expect(capturing)
                #expect(asked.count == 1)
                await model.discardTake()
            }
        }
    }
}
