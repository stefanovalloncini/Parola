import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A live session the test drives: lines go in by `push`, and Stop either ends the stream or parks for good.
private actor ScriptedLiveSession: StreamingTranscriber {
    private let stream: AsyncStream<StreamingEvent>
    private let events: AsyncStream<StreamingEvent>.Continuation
    private let parksOnStop: Bool

    init(parksOnStop: Bool = false) {
        (stream, events) = AsyncStream.makeStream()
        self.parksOnStop = parksOnStop
    }

    nonisolated func push(_ event: StreamingEvent) { events.yield(event) }

    func start(
        options: TranscriptionOptions, speakerLabeler: (any StreamingSpeakerLabeler)?, downloadProgress: (@Sendable (Double) -> Void)?
    ) async throws -> AsyncStream<StreamingEvent> { stream }

    func stop() async {
        if parksOnStop { try? await Task.sleep(for: .seconds(3600)) }
        events.finish()
    }

    func cancel() async { events.finish() }
    func currentModel() async -> String? { "openai_whisper-tiny" }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Live meeting landing", .serialized)
    struct LiveMeetingLandingTests {
        private func makeModel(clock: any Clock<Duration> = ContinuousClock()) -> AppModel {
            let model = AppModel(bootstrap: AppBootstrap(
                mode: .test,
                library: makeTempLibraryURL("live-meeting"),
                defaultsOverride: temporaryDefaults(),
                sideEffects: [],
                filePicker: TestFilePicker(),
                clock: clock
            ))
            model.recordingCountInSeconds = 0
            model.freeDiskSpaceProvider = { 50_000_000_000 }
            model.cardMetadataOperation = { _ in nil }
            return model
        }

        private func line(_ id: Int, _ text: String) -> StreamingEvent {
            .confirmed(TranscriptSegment(id: id, start: Double(id), end: Double(id) + 0.9, text: " " + text))
        }

        /// A Mac take with a scripted live session and two lines in, stopped; the model stays on its Stage.
        private func stopLiveTake(_ model: AppModel, session: ScriptedLiveSession, lines: [String]) async throws {
            await model.awaitModelListRefresh()
            model.selectedModel = "openai_whisper-tiny"
            model.liveTranscriberOverride = { _ in session }
            try await startMeteredTake(model, source: .systemAudio, seconds: 2)
            await waitUntil { model.liveMeeting?.session != nil && model.recording?.hasLiveText == true }
            for (index, text) in lines.enumerated() { session.push(line(index, text)) }
            await waitUntil { model.liveSegments.count == lines.count }
            model.stopRecordingAndTranscribe()
        }

        private func storedTexts(_ model: AppModel, _ id: LibraryEntry.ID) async throws -> [String] {
            try await model.library.load(id).document.transcript.segments.map { $0.text.trimmingCharacters(in: .whitespaces) }
        }

        @Test("the live transcript lands at once, then the full pass replaces it on the take's own audio")
        func passReplacesTheLiveTranscript() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words one", "live words two"])

                let entry = try #require(await landedEntry(model))
                let live = try await storedTexts(model, entry.id).joined(separator: " ").lowercased()
                #expect(live.contains("live words one") && live.contains("live words two"))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                #expect(replaced)
                let stored = try await model.library.load(entry.id)
                #expect(stored.document.transcript.modelName == "mock")
                #expect(stored.document.audioURL != nil)
                let cleared = await waitUntil { model.livePassStates[entry.id] == nil }
                #expect(cleared)
            }
        }

        @Test("a failed full pass keeps the live transcript")
        func failedPassKeepsTheLiveTranscript() async throws {
            try await withMocksCleared(.transcriber) {
                await MockTranscriberRegistry.shared.install(engineID: nil, response: MockTranscriberResponse(
                    failure: MockTranscriberFailure(code: .transcriptionFailed, message: "boom")
                ))
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["keep these words"])

                let entry = try #require(await landedEntry(model))
                let failed = await waitUntil { model.livePassStates[entry.id] == .failed }
                #expect(failed)
                #expect(try await storedTexts(model, entry.id) == ["keep these words"])
            }
        }

        @Test("an edit made while the pass runs stays, and the pass result is dropped")
        func editBeatsThePass() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["words before the edit"])

                let entry = try #require(await landedEntry(model))
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                try await model.library.mutateTranscript(for: entry.id) { $0.segments[0].text = "edited by hand" }
                await gate.open()

                let settled = await waitUntil { model.livePassStates[entry.id] == nil && model.runningLivePass == nil }
                #expect(settled)
                #expect(try await storedTexts(model, entry.id) == ["edited by hand"])
            }
        }

        @Test("another entry open when the pass lands is left alone, and the take's entry gets the pass")
        func otherOpenEntryIsUntouched() async throws {
            try await withMocksCleared(.transcriber) {
                let gate = MockTranscriberGate()
                await installMockTranscriber(segments: [(0, 1, "full pass words")], gate: gate)
                let model = makeModel()
                let other = try await model.library.add(
                    transcript: Transcript(
                        segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "another entry")], language: "en", modelName: "m"
                    ),
                    audioSource: nil
                )
                try await stopLiveTake(model, session: ScriptedLiveSession(), lines: ["live words"])

                let landed = await waitUntil { (await model.library.list().count) == 2 }
                #expect(landed)
                let live = await model.library.list().first { $0.id != other.id }
                let entry = try #require(live)
                _ = try await model.openEntry(other.id)
                let running = await waitUntil { model.livePassStates[entry.id] != nil }
                #expect(running)
                await gate.open()

                let replaced = await waitUntil { (try? await storedTexts(model, entry.id)) == ["full pass words"] }
                #expect(replaced)
                #expect(try await storedTexts(model, other.id) == ["another entry"])
                #expect(model.selectedEntryID == other.id)
                #expect(model.transcript?.segments.first?.text == "another entry")
            }
        }

        @Test("the full pass's line names the language check after the decode, and neither count goes back down")
        func passLineNamesTheLanguageCheck() async {
            let model = makeModel()
            let id = "live-pass-entry"
            model.livePassRun = 7
            model.livePassStates[id] = .running(nil)
            let handlers = model.makeLivePassHandlers(for: id, duration: 100, run: 7)

            handlers.onProgress?(50)
            handlers.onProgress?(30)
            await settle()
            #expect(model.livePassStates[id] == .running(0.5))

            handlers.onStage?(.checkingSignOffs)
            handlers.onProgress?(20)
            await settle()
            #expect(model.livePassStates[id] == .checkingSignOffs(0.2))

            handlers.onStage?(.checkingLanguages)
            handlers.onProgress?(10)
            handlers.onProgress?(5)
            await settle()
            #expect(model.livePassStates[id] == .checkingLanguages(0.1))

            #expect(LivePassLine.text(for: .checkingSignOffs(0.42)) == "Checking the endings… · 42%")
            #expect(LivePassLine.text(for: .checkingSignOffs(nil)) == "Checking the endings…")
            #expect(ParolaAutomationServer.livePassReading(.checkingSignOffs(0.42)) == ("checkingSignOffs", 0.42))

            #expect(LivePassLine.text(for: .checkingLanguages(0.42)) == "Checking for other languages… · 42%")
            #expect(LivePassLine.text(for: .checkingLanguages(nil)) == "Checking for other languages…")
            #expect(ParolaAutomationServer.livePassReading(.checkingLanguages(0.42)) == ("checkingLanguages", 0.42))
        }

        @Test("a take whose mic track is still unfolded keeps its live text and runs no pass")
        func unfoldedMicTrackRunsNoPass() async throws {
            let model = makeModel()
            let live = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "live words")], language: "en", modelName: "stub"
            )
            let entry = try await model.library.add(transcript: live, audioSource: nil, category: .meeting)
            model.micTrackRecords[entry.id] = MicTrackRecord(
                generation: 0, mic: StoppedMicTrack(file: URL(fileURLWithPath: "/tmp/unfolded-mic.wav"), offset: 0)
            )
            let pass = LivePass(
                entryID: entry.id, options: TranscriptionOptions(model: "openai_whisper-tiny"), snapshot: EntryEdits(),
                live: live, source: .systemAudio, category: .meeting, title: "Call", takeID: 7, audioDuration: 1
            )

            let outcome = try await withCheckedThrowingContinuation { continuation in
                model.recordingOutcomeWaiters.append(RecordingOutcomeWaiter(id: UUID(), takeID: 7, continuation: continuation))
                model.scheduleLivePass(for: entry, pass: pass)
            }

            #expect(outcome == live.text)
            #expect(model.livePassQueue.isEmpty)
            #expect(model.livePassStates[entry.id] == nil)
            #expect(try await storedTexts(model, entry.id) == ["live words"])
        }

        @Test("a live session whose stop never returns doesn't hold the take: the audio is saved and the take lands the old way")
        func parkedStopLandsTheOldWay() async throws {
            try await withMocksCleared(.transcriber) {
                await installMockTranscriber(segments: [(0, 1, "pass first words")])
                let clock = TestClock()
                let model = makeModel(clock: clock)
                try await stopLiveTake(model, session: ScriptedLiveSession(parksOnStop: true), lines: ["live words"])

                let waiting = await waitUntil { clock.sleeperCount > 0 }
                #expect(waiting)
                clock.advance(by: .seconds(15))

                let entry = try #require(await landedEntry(model))
                #expect(try await storedTexts(model, entry.id) == ["pass first words"])
                #expect(model.livePassStates.isEmpty)
                #expect(try await model.library.load(entry.id).document.audioURL != nil)
            }
        }
    }
}
