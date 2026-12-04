import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

@Suite("How long models stay loaded", .serialized)
struct ModelKeepLoadedTests {
    private actor LoadCountingTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private var loaded: String?
        private(set) var loads = 0

        func load(model: String) async throws {
            loads += 1
            loaded = model
        }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "one")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private struct Rig {
        let session: TranscriptionSession
        let transcriber: LoadCountingTranscriber
        let audio: URL
        let clock: TestClock

        func run() async throws {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: TranscriptionOptions(model: "openai_whisper-tiny"))
        }
    }

    private func makeRig() async throws -> Rig {
        let transcriber = LoadCountingTranscriber()
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in transcriber }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-keep-loaded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ModelStore(modelsDirectory: directory)
        try store.seedInstalledModel("openai_whisper-tiny")
        let audio = directory.appendingPathComponent("input.wav")
        try Data("RIFFstub".utf8).write(to: audio)
        let clock = TestClock()
        let session = TranscriptionSession(modelStore: store, registry: registry, clock: clock, observesMemoryPressure: false)
        return Rig(session: session, transcriber: transcriber, audio: audio, clock: clock)
    }

    private func poll(until condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    @Test("kept until quit, a model outlasts any idle wait, and memory pressure still frees it")
    func untilQuit() async throws {
        let rig = try await makeRig()
        await rig.session.setIdleTimeout(.infinity)
        try await rig.run()
        await rig.clock.waitForSleeper()
        rig.clock.advance(by: .seconds(1_000_000))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.session.currentModel() == "openai_whisper-tiny")

        await rig.session.unloadUnderPressure()
        #expect(await rig.session.currentModel() == nil)
    }

    @Test("a shorter wait applies to a model already idle")
    func shorterWaitRearms() async throws {
        let rig = try await makeRig()
        try await rig.run()
        await rig.clock.waitForSleeper(count: 2)
        await rig.session.setIdleTimeout(5)
        await rig.clock.waitForSleeper(count: 2)
        rig.clock.advance(by: .seconds(4))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.session.currentModel() == "openai_whisper-tiny")

        rig.clock.advance(by: .seconds(1))
        let unloaded = await poll { await rig.session.currentModel() == nil }
        #expect(unloaded)
    }

    private static func liveStore() -> ModelStore {
        ModelStore(modelsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("keep-loaded-live-\(UUID().uuidString)"))
    }

    @Test("kept until quit, a live model outlasts any idle wait, and memory pressure still frees it")
    func liveUntilQuit() async throws {
        let probe = CacheProbe()
        let clock = TestClock()
        let cache = StreamingModelCache.probing(probe, clock: clock)
        await cache.setIdleTimeout(nil)
        await cache.warm("openai_whisper-tiny", store: Self.liveStore())
        clock.advance(by: .seconds(1_000_000))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await cache.residentModelNames() == ["openai_whisper-tiny"])
        #expect(clock.sleeperCount == 0)

        await cache.unloadUnleased()
        #expect(await cache.residentModelNames().isEmpty)
    }

    @Test("unloading after each use leaves a live warm-up with nothing to load")
    func liveAfterEachUse() async {
        let probe = CacheProbe()
        let cache = StreamingModelCache.probing(probe)
        await cache.setIdleTimeout(.zero)
        await cache.warm("openai_whisper-tiny", store: Self.liveStore())
        #expect(probe.loads.value == 0)
    }

    @Test("unloading after each use frees the model as its run ends, and a warm-up loads nothing")
    func afterEachUse() async throws {
        let rig = try await makeRig()
        await rig.session.setIdleTimeout(0)
        try await rig.run()
        let unloaded = await poll { await rig.session.currentModel() == nil }
        #expect(unloaded)

        await rig.session.prewarm(modelName: "openai_whisper-tiny")
        #expect(await rig.transcriber.loads == 1)
        #expect(await rig.session.currentModel() == nil)
    }
}
