import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcription session idle policy")
struct TranscriptionSessionIdleTests {
    actor IdleStubTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        nonisolated let nameGate = UninterruptibleGate()
        private var loaded: String?
        private var gatesNextName = false

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }

        func loadedModelName() async -> String? {
            if gatesNextName {
                gatesNextName = false
                await nameGate.wait()
            }
            return loaded
        }

        func gateNextNameRead() { gatesNextName = true }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en",
                modelName: loaded ?? "?",
                sourceURL: url,
                durationSeconds: 1
            )
        }
    }

    private func makeSession(
        clock: TestClock,
        transcriber: @escaping @Sendable () -> IdleStubTranscriber = { IdleStubTranscriber() }
    ) async throws -> (session: TranscriptionSession, audioURL: URL) {
        let registry = EngineRegistry()
        await registry.register(
            engineID: .whisperKit,
            capabilities: .whisperKitDefaults
        ) { _ in transcriber() }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-idle-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        let session = TranscriptionSession(
            modelStore: store, registry: registry, clock: clock, observesMemoryPressure: false
        )
        let audioURL = dir.appendingPathComponent("input.wav")
        try Data("RIFFstub".utf8).write(to: audioURL)
        return (session, audioURL)
    }

    private func poll(
        budget: Duration = .seconds(120),
        until condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + budget
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    @Test("diarizer unloads at its short idle while the model stays warm; model unloads at the long idle")
    func splitIdleUnload() async throws {
        let clock = TestClock()
        let (session, audioURL) = try await makeSession(clock: clock)
        _ = try await session.transcribe(
            source: FileAudioSource(url: audioURL),
            options: TranscriptionOptions(model: "openai_whisper-tiny")
        )

        let bothTimersArmed = await poll { clock.sleeperCount == 2 }
        #expect(bothTimersArmed, "expected separate diarizer and model idle timers")

        clock.advance(by: .seconds(60))
        let diarizerDropped = await poll { await session.diarizer.unloadCount >= 1 }
        #expect(diarizerDropped, "diarizer should unload at the 60s idle")
        #expect(await session.currentModel() == "openai_whisper-tiny", "ASR model must stay warm past the diarizer idle")

        clock.advance(by: .seconds(540))
        let modelDropped = await poll { await session.currentModel() == nil }
        #expect(modelDropped, "ASR model should unload at the 600s idle")
    }

    @Test("a new transcribe within the diarizer idle window rearms both timers")
    func newWorkRearmsTimers() async throws {
        let clock = TestClock()
        let (session, audioURL) = try await makeSession(clock: clock)
        let options = TranscriptionOptions(model: "openai_whisper-tiny")
        _ = try await session.transcribe(source: FileAudioSource(url: audioURL), options: options)
        _ = await poll { clock.sleeperCount == 2 }

        clock.advance(by: .seconds(30))
        _ = try await session.transcribe(source: FileAudioSource(url: audioURL), options: options)
        _ = await poll { clock.sleeperCount == 2 }

        clock.advance(by: .seconds(45))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await session.diarizer.unloadCount == 0, "75s after first use but 45s after the last: no unload yet")
        #expect(await session.currentModel() == "openai_whisper-tiny")

        await session.unloadModel()
    }

    @Test("an idle unload that comes due while the slot is held waits for it, then unloads")
    func idleUnloadWaitsForTheSlot() async throws {
        let clock = TestClock()
        let stub = IdleStubTranscriber()
        let (session, audioURL) = try await makeSession(clock: clock) { stub }
        _ = try await session.transcribe(
            source: FileAudioSource(url: audioURL),
            options: TranscriptionOptions(model: "openai_whisper-tiny")
        )
        await clock.waitForSleeper(count: 2)
        await stub.gateNextNameRead()
        defer { stub.nameGate.open() }
        let check = GuardedTask { await session.unloadModel(ifLoaded: "openai_whisper-base") }
        await stub.nameGate.arrivals.wait(atLeast: 1, "the name check to hold the slot")

        clock.advance(by: .seconds(600))
        await pollUntil("both idle unloads to queue for the slot") { await session.queuedRunCount == 2 }
        #expect(await session.currentModel() == "openai_whisper-tiny", "nothing unloads while the slot is held")
        #expect(await session.diarizer.unloadCount == 0)

        stub.nameGate.open()
        _ = try await check.value("the name check to finish")
        await pollUntil("the idle unload once the slot is free") { await session.currentModel() == nil }
    }
}
