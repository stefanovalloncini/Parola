import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Parks a flush step until opened, deaf to cancellation, and counts who reached it.
private actor StuckStep {
    private(set) var arrivals = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrivals += 1
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

@MainActor
private final class QuitAnswer {
    var value: Bool?
}

@MainActor
@Suite("Quit flush")
struct QuitFlushTests {
    private func makeModel(clock: TestClock, libraryURL: URL = makeTempLibraryURL("quit-flush")) -> AppModel {
        AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: libraryURL,
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: TestFilePicker(),
            clock: clock
        ))
    }

    @Test("a transcript edit still waiting for its save is on disk when the quit says yes")
    func pendingEditLandsBeforeTheReply() async throws {
        let model = makeModel(clock: TestClock())
        let seeded = try await LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil).add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "said once")],
                language: "en",
                modelName: "stub"
            ),
            audioSource: nil,
            category: .transcription
        )
        await model.library.dropCaches()
        model.loadEntry(seeded.id)
        #expect(await waitUntil { model.selectedEntryID == seeded.id && model.transcript != nil })
        model.editSegment(id: 0, newText: "edited just before quitting")
        let quit = QuitAnswer()

        let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }) { quit.value = $0 }

        try #require(reply == .terminateLater)
        #expect(await waitUntil { quit.value != nil })
        #expect(quit.value == true)
        let stored = try ParolaDocument.read(at: seeded.bundleURL).transcript
        #expect(stored.segments.map(\.text) == ["edited just before quitting"])
    }

    @Test("a quit asked for while the last one is still writing is turned down")
    func secondQuitIsRefused() async {
        let model = makeModel(clock: TestClock())
        let first = QuitAnswer()

        let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }) { first.value = $0 }
        let again = AppDelegate.terminateReply(for: model, ask: { .keepRecording }) { _ in }

        #expect(reply == .terminateLater)
        #expect(again == .terminateCancel)
        #expect(await waitUntil { first.value != nil })
        #expect(first.value == true)
    }

    @Test("a flush step that never returns holds the quit only until its limit passes on the model's clock, and is logged by name")
    func stuckStepIsBounded() async throws {
        let clock = TestClock()
        let model = makeModel(clock: clock)
        let stuck = StuckStep()
        let quit = QuitAnswer()
        let sink = CapturingDiagnosticsSink()
        let sleepersBefore = clock.sleeperCount

        try await ParolaLog.withSink(sink) {
            let reply = AppDelegate.terminateReply(
                for: model, ask: { .keepRecording }, flushDiagnostics: { await stuck.wait() }
            ) { quit.value = $0 }
            try #require(reply == .terminateLater)
            #expect(await waitUntil { await stuck.arrivals == 1 && clock.sleeperCount > sleepersBefore })
            #expect(quit.value == nil, "the step is still running and the limit has not passed")

            clock.advance(by: model.quitFlushLimit)

            #expect(await waitUntil { quit.value != nil })
        }
        await stuck.open()

        #expect(quit.value == true)
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == ["the quit's flush ran out of time with diagnostics unfinished"])
    }
}
