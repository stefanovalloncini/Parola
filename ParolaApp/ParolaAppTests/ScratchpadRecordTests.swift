import AppKit
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private final class StillHotkey: HotkeyMonitor {
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {}
    func stop() async {}
}

private actor HelloRecorder: DictationRecorder {
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { "hello there" }
    func stopAndDiscard() async {}
}

private struct LoggingInserter: TextInserter {
    let log: OSAllocatedUnfairLock<[String]>
    func insert(_ text: String) async throws { log.withLock { $0.append(text) } }
}

@MainActor
@Suite("Scratchpad record and copy", .serialized)
struct ScratchpadRecordTests {
    @Test("Record and Copy dictates into the Scratchpad and copies the take; the next press goes to the app as before", .timeLimit(.minutes(1)))
    func recordsIntoTheScratchpad() async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("scratchpad-record"))
        model.settings.dictationPerAppOverridesJSON = "{}"
        model.settings.dictationModelRaw = "openai_whisper-tiny"
        model.settings.useStreaming = false
        let scratchpad = ScratchpadController(autosaveName: nil)
        scratchpad.pasteboard = NSPasteboard(name: NSPasteboard.Name("app.parola.test.scratchpad.\(UUID().uuidString)"))
        scratchpad.model = model
        model.scratchpad = scratchpad
        scratchpad.text = "Earlier note"
        let pasted = OSAllocatedUnfairLock<[String]>(initialState: [])
        let controller = model.dictationController
        controller.hotkeyFactory = { _, _ in StillHotkey() }
        controller.recorderFactory = { _ in HelloRecorder() }
        controller.inserterFactory = { LoggingInserter(log: pasted) }
        controller.targetReader = { _ in nil }
        defer { model.abortDictation() }

        scratchpad.toggleRecording()
        #expect(model.settings.dictationEnabled)
        await waitUntil { controller.state == .listening }
        #expect(scratchpad.isRecording)
        scratchpad.toggleRecording()
        await waitUntil { scratchpad.text == "Earlier note\nhello there" }

        #expect(scratchpad.text == "Earlier note\nhello there")
        #expect(scratchpad.pasteboard.string(forType: .string) == "hello there")
        #expect(pasted.withLock { $0 }.isEmpty)
        await waitUntil { !scratchpad.isRecording }
        #expect(!scratchpad.isRecording)
        await waitUntil { model.dictationHistory.records.count == 1 }
        #expect(model.dictationHistory.records.first?.bundleID == nil)

        controller.simulatePress()
        await waitUntil { controller.state == .listening }
        controller.simulateRelease()
        await waitUntil { pasted.withLock { $0 } == ["hello there"] }
        #expect(scratchpad.text == "Earlier note\nhello there")
    }
}
