import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Transcript timestamps")
struct TranscriptTimestampsTests {
    @Test("times read as minutes and seconds, with milliseconds when asked, and not at all when hidden")
    func text() {
        #expect(TranscriptTimestamps().text(65.432) == "01:05")
        #expect(TranscriptTimestamps(shown: true, milliseconds: true).text(65.432) == "01:05.432")
        #expect(TranscriptTimestamps(shown: false, milliseconds: false).text(65.432) == nil)
        #expect(TranscriptTimestamps(shown: false, milliseconds: true).text(65.432) == nil)
    }

    @Test("a one-voice paragraph has no header while times are hidden; a named turn keeps its name")
    func headerWithHiddenTimes() {
        let hidden = TranscriptTimestamps(shown: false, milliseconds: false)
        #expect(!TurnHeader.isShown(ContinuousChunks.Heading(label: nil, start: 3), timestamps: hidden))
        #expect(TurnHeader.isShown(ContinuousChunks.Heading(label: "Ada", start: 3), timestamps: hidden))
        #expect(TurnHeader.isShown(ContinuousChunks.Heading(label: nil, start: 3), timestamps: TranscriptTimestamps()))
    }

    @Test("timestamps show without milliseconds by default, and both choices persist and reload")
    func persistsAndReloads() {
        let defaults = temporaryDefaults()
        let first = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("timestamps"))
        #expect(first.transcriptTimestamps == TranscriptTimestamps(shown: true, milliseconds: false))

        first.showTranscriptTimestamps = false
        first.showTimestampMilliseconds = true
        #expect(defaults.bool(forKey: "showTranscriptTimestamps") == false)
        #expect(defaults.bool(forKey: "showTimestampMilliseconds"))

        let second = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("timestamps"))
        #expect(second.transcriptTimestamps == TranscriptTimestamps(shown: false, milliseconds: true))

        defaults.set(true, forKey: "showTranscriptTimestamps")
        second.reloadSettings()
        #expect(second.transcriptTimestamps.shown)
    }

    @Test("both switches sit in the View menu, the Format menu and Customization, milliseconds greyed while times are hidden")
    func switchesAreOffered() throws {
        let commands = try source("Views/AppCommands")
        #expect(commands.contains(#"Toggle("Show Timestamps", isOn: $model.showTranscriptTimestamps)"#))
        #expect(commands.contains(#"Toggle("Show Milliseconds", isOn: $model.showTimestampMilliseconds)"#))
        let format = try source("Views/Transcript/TranscriptToolbar")
        #expect(format.contains("$model.showTranscriptTimestamps"))
        #expect(format.contains("$model.showTimestampMilliseconds"))
        #expect(format.contains(".disabled(!model.showTranscriptTimestamps)"))
        let pane = try source("Views/Settings/CustomizationPane")
        #expect(pane.contains("$model.showTranscriptTimestamps"))
        #expect(pane.contains("$model.showTimestampMilliseconds"))
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("ParolaApp/\(path).swift"), encoding: .utf8)
    }
}
