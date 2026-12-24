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
    var all: [Bool] = []
}

/// Stands in for the quit's run-loop backstop: holds what it was armed with, and fires only when a test says so.
@MainActor
final class QuitBackstopProbe {
    private(set) var delay: Duration?
    private var armed: (@MainActor @Sendable () -> Void)?

    var backstop: QuitBackstop {
        QuitBackstop { [self] delay, fire in
            self.delay = delay
            armed = fire
        }
    }

    func fire() { armed?() }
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

    /// A one-segment entry, open in the model.
    private func openedEntry(in model: AppModel) async throws -> LibraryEntry {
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
        return seeded
    }

    @Test("a quit writes the words still being typed")
    func wordsBeingTypedAreWritten() async throws {
        let clock = TestClock()
        let model = makeModel(clock: clock)
        let entry = try await openedEntry(in: model)
        model.transcriptTextFlush = TranscriptTextFlush(owner: ObjectIdentifier(model)) {
            _ = model.commitTranscriptText(
                entryID: entry.id, runs: [TranscriptTextRun(segmentID: 0, text: "said twice", paragraph: 0)],
                layout: TranscriptParagraphBuilder.Options(showsSpeakers: false), actionName: "Typing"
            )
        }
        await QuitFlush(model: model, flushDiagnostics: nil).run()
        let stored = try await LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil).load(entry.id)
        #expect(stored.document.transcript.segments.map(\.text) == ["said twice"])
    }

    @Test("a transcript edit still waiting for its save is on disk when the quit says yes, and the teardown owes nothing")
    func pendingEditLandsBeforeTheReply() async throws {
        let model = makeModel(clock: TestClock())
        let seeded = try await openedEntry(in: model)
        model.editSegment(id: 0, newText: "edited just before quitting")
        let quit = QuitAnswer()

        let reply = AppDelegate.terminateReply(
            for: model, ask: { .keepRecording }, backstop: QuitBackstopProbe().backstop
        ) { quit.value = $0 }

        try #require(reply == .terminateLater)
        #expect(await waitUntil { quit.value != nil })
        #expect(quit.value == true)
        let stored = try ParolaDocument.read(at: seeded.bundleURL).transcript
        #expect(stored.segments.map(\.text) == ["edited just before quitting"])
        #expect(AppDelegate.terminateFlush(for: model) == .none)
    }

    @Test("an edit made while the quit's flush runs is left for the teardown to write")
    func editDuringTheFlushIsOwedAtTerminate() async throws {
        let model = makeModel(clock: TestClock())
        _ = try await openedEntry(in: model)
        let stuck = StuckStep()
        let quit = QuitAnswer()

        let reply = AppDelegate.terminateReply(
            for: model, ask: { .keepRecording }, flushDiagnostics: { await stuck.wait() }, backstop: QuitBackstopProbe().backstop
        ) { quit.value = $0 }
        try #require(reply == .terminateLater)
        #expect(await waitUntil { await stuck.arrivals == 1 })
        model.editSegment(id: 0, newText: "typed while the quit flushed")
        await stuck.open()

        #expect(await waitUntil { quit.value != nil })
        #expect(quit.value == true)
        #expect(AppDelegate.terminateFlush(for: model) == .owed)
    }

    @Test("a step that never returns is logged with the steps it held back, in their order")
    func stuckStepNamesTheStepsBehindIt() async {
        let stuck = StuckStep()
        let flush = QuitFlush(steps: [(.library, { await stuck.wait() }), (.watchedFolderBaselines, {}), (.diagnostics, {})])
        let running = Task { await flush.run() }
        #expect(await waitUntil { await stuck.arrivals == 1 })
        let sink = CapturingDiagnosticsSink()

        ParolaLog.withSink(sink) { flush.reportUnfinished() }

        #expect(sink.records.map(\.message.rendered) == [
            "the quit's flush ran out of time with library unfinished and watchedFolderBaselines, diagnostics not reached",
        ])
        await stuck.open()
        await running.value
    }

    @Test("a quit whose work never ends is answered once, by its run-loop backstop after its limits and a second, which lets a later quit through")
    func backstopAnswersAStuckIdleQuit() async throws {
        let model = makeModel(clock: TestClock())
        let stuck = StuckStep()
        let probe = QuitBackstopProbe()
        let quit = QuitAnswer()
        let sink = CapturingDiagnosticsSink()

        try await ParolaLog.withSink(sink) {
            let reply = AppDelegate.terminateReply(
                for: model, ask: { .keepRecording }, flushDiagnostics: { await stuck.wait() }, backstop: probe.backstop
            ) { quit.all.append($0) }
            try #require(reply == .terminateLater)
            #expect(probe.delay == model.quitFlushLimit + .seconds(1))
            let arrived = await waitUntil { await stuck.arrivals == 1 }
            #expect(arrived)

            probe.fire()

            try #require(quit.all == [true])
            #expect(!model.quitPending, "a quit AppKit never carried out can be asked for again")
            await stuck.open()
            let finishedLate = await waitUntil { sink.records.contains { $0.message.rendered == "the quit's work finished after its backstop had answered" } }
            #expect(finishedLate)
        }

        #expect(quit.all == [true])
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == [
            "the quit's backstop answered for it in phase flushing",
            "the quit's flush ran out of time with diagnostics unfinished",
        ])
    }

    @Test("a backstop that answers while the flush runs names the step it cut, and leaves the teardown its bounded write")
    func backstopDuringTheFlushNamesTheCutStep() async throws {
        let model = makeModel(clock: TestClock())
        let stuck = StuckStep()
        let probe = QuitBackstopProbe()
        let quit = QuitAnswer()
        let sink = CapturingDiagnosticsSink()

        try await ParolaLog.withSink(sink) {
            let reply = AppDelegate.terminateReply(
                for: model, ask: { .keepRecording }, flushDiagnostics: { await stuck.wait() }, backstop: probe.backstop
            ) { quit.all.append($0) }
            try #require(reply == .terminateLater)
            let arrived = await waitUntil { await stuck.arrivals == 1 }
            #expect(arrived)

            probe.fire()
        }

        try #require(quit.all == [true])
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == [
            "the quit's backstop answered for it in phase flushing",
            "the quit's flush ran out of time with diagnostics unfinished",
        ])
        #expect(AppDelegate.terminateFlush(for: model) == .owed, "the exit would cut the flush short, so the teardown writes again")
        await stuck.open()
    }

    @Test("with no model the teardown writes the diagnostics log alone, and nothing reads as missed")
    func noModelOwesOnlyTheDiagnostics() {
        #expect(AppDelegate.terminateFlush(for: nil) == .diagnosticsOnly)
    }

    @Test("in the unit-test host a quit arms no run-loop timer unless a test hands it a backstop")
    func testHostArmsNoBackstop() {
        #expect(QuitBackstop.standard() == nil)
        #expect(QuitBackstop.standard(environment: [:]) != nil)
    }

    @Test("a quit asked for while the last one is still writing is turned down")
    func secondQuitIsRefused() async {
        let model = makeModel(clock: TestClock())
        let first = QuitAnswer()

        let probe = QuitBackstopProbe()
        let reply = AppDelegate.terminateReply(for: model, ask: { .keepRecording }, backstop: probe.backstop) { first.value = $0 }
        let again = AppDelegate.terminateReply(for: model, ask: { .keepRecording }, backstop: probe.backstop) { _ in }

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
                for: model, ask: { .keepRecording }, flushDiagnostics: { await stuck.wait() }, backstop: QuitBackstopProbe().backstop
            ) { quit.value = $0 }
            try #require(reply == .terminateLater)
            let parked = await waitUntil { await stuck.arrivals == 1 && clock.sleeperCount > sleepersBefore }
            #expect(parked)
            #expect(quit.value == nil, "the step is still running and the limit has not passed")

            clock.advance(by: model.quitFlushLimit)

            let answered = await waitUntil { quit.value != nil }
            #expect(answered)
        }
        await stuck.open()

        #expect(quit.value == true)
        let errors = sink.records.filter { $0.category == .appLifecycle && $0.level == .error }
        #expect(errors.map(\.message.rendered) == ["the quit's flush ran out of time with diagnostics unfinished"])
    }
}
