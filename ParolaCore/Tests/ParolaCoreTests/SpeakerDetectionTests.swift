import ArgmaxCore
import Clocks
import class ParolaTestSupport.TestClock
import Foundation
import os
import Testing
@preconcurrency import SpeakerKit
@testable import ParolaCore

@Suite("Speaker detection")
struct SpeakerDetectionTests {
    private struct Stop: Error {}

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-speakers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let oneSegment = Transcript(
        segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
        language: "en", modelName: "m"
    )

    @Test("SpeakerKit's Hub resolves to the folder the store counts and deletes, not its Documents default")
    func speakerKitLandsInTheModelsFolder() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ModelStore(modelsDirectory: dir)

        let config = DiarizationService.speakerKitConfig(downloadBase: store.directory)
        let location = ModelDownloader(config: config.modelDownloadConfig).localRepoLocation()

        #expect(location.standardizedFileURL.path == store.directory(of: .file).standardizedFileURL.path)
    }

    @Test("a first run checks for room before SpeakerKit fetches anything, then hands it the models folder")
    func roomCheckComesBeforeTheDownload() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bases = OSAllocatedUnfairLock(initialState: [URL]())
        let loader: DiarizationService.KitLoader = { base, _ in
            bases.withLock { $0.append(base) }
            throw Stop()
        }
        let audio = dir.appendingPathComponent("none.wav")

        let full = ModelStore(modelsDirectory: dir.appendingPathComponent("full"), diskSpace: DiskSpace.fixed(0))
        await #expect(throws: ParolaError.self) {
            _ = try await DiarizationService(store: full, loadKit: loader).diarize(transcript: oneSegment, audioURL: audio)
        }
        #expect(bases.withLock { $0 }.isEmpty)

        let roomy = ModelStore(modelsDirectory: dir.appendingPathComponent("roomy"), diskSpace: DiskSpace.fixed(50_000_000_000))
        await #expect(throws: Stop.self) {
            _ = try await DiarizationService(store: roomy, loadKit: loader).diarize(transcript: oneSegment, audioURL: audio)
        }
        #expect(bases.withLock { $0 } == [roomy.directory])
    }

    @Test("an unload asked for while a diarization runs lands once it ends")
    func unloadWaitsForARunningDiarization() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let loading = UninterruptibleGate()
        defer { loading.open() }
        let store = ModelStore(modelsDirectory: dir, diskSpace: DiskSpace.fixed(50_000_000_000))
        let service = DiarizationService(store: store) { _, _ in
            await loading.wait()
            throw Stop()
        }
        let running = GuardedTask {
            try await service.diarize(transcript: oneSegment, audioURL: dir.appendingPathComponent("none.wav"))
        }
        await loading.arrivals.wait(atLeast: 1, "the diarization to start")

        await service.unload()
        #expect(await service.unloadCount == 0, "the running diarization keeps its models")

        loading.open()
        await #expect(throws: Stop.self) { _ = try await running.value("the diarization to end") }
        #expect(await service.unloadCount == 1)
    }

    @Test("two diarizations that start together share one SpeakerKit load, and both hear it move on")
    func concurrentDiarizationsShareOneLoad() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let loading = UninterruptibleGate()
        defer { loading.open() }
        let store = ModelStore(modelsDirectory: dir, diskSpace: DiskSpace.fixed(50_000_000_000))
        let service = DiarizationService(store: store) { _, onActivity in
            await loading.wait()
            onActivity()
            throw Stop()
        }
        let audio = dir.appendingPathComponent("none.wav")
        let firstHeard = Awaitable(0)
        let secondHeard = Awaitable(0)
        let first = GuardedTask {
            try await service.diarize(transcript: oneSegment, audioURL: audio, onActivity: { firstHeard.increment() })
        }
        await loading.arrivals.wait(atLeast: 1, "the first diarization to start loading SpeakerKit")
        let second = GuardedTask {
            try await service.diarize(transcript: oneSegment, audioURL: audio, onActivity: { secondHeard.increment() })
        }
        await pollUntil("the second diarization to reach the load") { await service.running == 2 }
        loading.open()

        await #expect(throws: Stop.self) { _ = try await first.value("the first diarization to end") }
        await #expect(throws: Stop.self) { _ = try await second.value("the second diarization to end") }
        #expect(loading.arrivals.value == 1)
        #expect(firstHeard.value == 1)
        #expect(secondHeard.value == 1, "a diarization waiting on another's load hears it, so its stall deadline does not run out")
    }

    @Test("a diarization cancelled while it shares a SpeakerKit load leaves the other one to load on its own")
    func cancelledDiarizationLeavesTheSharedLoad() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let loading = UninterruptibleGate()
        defer { loading.open() }
        let store = ModelStore(modelsDirectory: dir, diskSpace: DiskSpace.fixed(50_000_000_000))
        let service = DiarizationService(store: store) { _, _ in
            await loading.wait()
            if Task.isCancelled { throw CancellationError() }
            throw Stop()
        }
        let audio = dir.appendingPathComponent("none.wav")
        let first = GuardedTask { try await service.diarize(transcript: oneSegment, audioURL: audio) }
        await loading.arrivals.wait(atLeast: 1, "the first diarization to start loading SpeakerKit")
        let second = GuardedTask { try await service.diarize(transcript: oneSegment, audioURL: audio) }
        await pollUntil("the second diarization to reach the load") { await service.running == 2 }
        first.cancel()
        loading.open()

        await #expect(throws: CancellationError.self) { _ = try await first.value("the cancelled diarization to end") }
        await #expect(throws: Stop.self) { _ = try await second.value("the other diarization to end") }
    }

    @Test("a diarizer that stops moving on lands the transcript without speakers, marked, after its own stage")
    func stalledDiarizerKeepsTheTranscript() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (session, audioURL) = try await makeSession(in: dir)
        let clock = TestClock()
        await session.useSpeakerDeadline(quietFor: .seconds(180), clock: clock)
        let wedge = UninterruptibleGate()
        defer { wedge.open() }
        await session.useDiarization { transcript, _, _ in
            await wedge.wait()
            return transcript
        }
        let stages = OSAllocatedUnfairLock(initialState: [TranscribeStage]())

        let run = Task {
            try await session.transcribe(
                source: FileAudioSource(url: audioURL),
                options: TranscriptionOptions(model: "openai_whisper-tiny", diarize: true),
                stageHandler: { stage in stages.withLock { $0.append(stage) } }
            )
        }
        await wedge.arrivals.wait(atLeast: 1, "the diarizer to start")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(180))
        let transcript = try await run.value
        await session.unloadModel()

        #expect(transcript.segments.map(\.text) == ["Hello there."])
        #expect(transcript.segments.allSatisfy { $0.speaker == nil })
        #expect(transcript.speakersSkipped == .tookTooLong)
        #expect(stages.withLock { $0 }.last == .detectingSpeakers)
    }

    @Test("a diarizer that throws lands the transcript without speakers, marked as failed")
    func failedDiarizerKeepsTheTranscript() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (session, audioURL) = try await makeSession(in: dir)
        await session.useDiarization { _, _, _ in throw Stop() }

        let transcript = try await session.transcribe(
            source: FileAudioSource(url: audioURL),
            options: TranscriptionOptions(model: "openai_whisper-tiny", diarize: true)
        )
        await session.unloadModel()

        #expect(transcript.segments.map(\.text) == ["Hello there."])
        #expect(transcript.segments.allSatisfy { $0.speaker == nil })
        #expect(transcript.speakersSkipped == .failed)
    }

    @Test("each beat starts the quiet wait over, so work that keeps reporting is never cut off")
    func beatsPushTheDeadlineBack() async throws {
        let clock = TestClock()
        let started = UninterruptibleGate()
        let beaten = UninterruptibleGate()
        let finish = UninterruptibleGate()
        defer { started.open(); finish.open() }

        let run = Task {
            try await StallDeadline.run(quietFor: .seconds(10), clock: clock) { beat in
                await started.wait()
                beat()
                beaten.open()
                await finish.wait()
                return "done"
            }
        }
        await clock.waitForSleeper()
        started.open()
        await beaten.wait()
        clock.advance(by: .seconds(10))
        await clock.waitForSleeper()
        finish.open()

        #expect(try await run.value == "done")
    }

    private func makeSession(in dir: URL) async throws -> (TranscriptionSession, URL) {
        let registry = EngineRegistry()
        let response = MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1.5, text: "Hello there.")],
            language: "en", modelName: "mock"
        )
        await registry.register(
            engineID: .whisperKit,
            capabilities: .whisperKitDefaults,
            factory: { _ in MockTranscriber.make(response: response, clock: ImmediateClock()) }
        )
        let audioURL = dir.appendingPathComponent("input.wav")
        try Data("RIFFstub".utf8).write(to: audioURL)
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return (TranscriptionSession(modelStore: store, registry: registry, observesMemoryPressure: false), audioURL)
    }
}
