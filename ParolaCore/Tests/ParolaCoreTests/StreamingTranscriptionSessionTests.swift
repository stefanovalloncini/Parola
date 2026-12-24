import AVFoundation
import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private final class RecordingLabeler: StreamingSpeakerLabeler {
    struct Call {
        var samples: [Float]
        var windowStartTime: TimeInterval
        var sampleRate: Double
    }

    private let state = OSAllocatedUnfairLock<[Call]>(initialState: [])
    private let result: String?

    init(result: String?) {
        self.result = result
    }

    func labelSpeaker(
        for segment: TranscriptSegment,
        audioWindow: ArraySlice<Float>,
        windowStartTime: TimeInterval,
        sampleRate: Double
    ) async -> String? {
        state.withLock {
            $0.append(Call(
                samples: Array(audioWindow),
                windowStartTime: windowStartTime,
                sampleRate: sampleRate
            ))
        }
        return result
    }

    var calls: [Call] { state.withLock { $0 } }
}

/// Stands in for the mic and the decoder, so a whole take runs without a model.
private final class TakeHarness: Sendable {
    private struct State {
        var ingest: (@Sendable ([Float]) -> Void)?
        var decodes = 0
        var lastDecodeSampleCount = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let captureStarted = TestSignal()

    func install(_ ingest: @escaping @Sendable ([Float]) -> Void) {
        state.withLock { $0.ingest = ingest }
        captureStarted.fire()
    }

    func recordDecode(sampleCount: Int) {
        state.withLock {
            $0.decodes += 1
            $0.lastDecodeSampleCount = sampleCount
        }
    }

    var installed: Bool { state.withLock { $0.ingest != nil } }
    var decodes: Int { state.withLock { $0.decodes } }
    var lastDecodeSampleCount: Int { state.withLock { $0.lastDecodeSampleCount } }

    func push(_ samples: [Float]) {
        let ingest = state.withLock { $0.ingest }
        ingest?(samples)
    }
}

private func eventually(timeoutMs: Int = 120_000, _ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
    while !Task.isCancelled, ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return await condition()
}

private func launchTake(
    on session: StreamingTranscriptionSession,
    persister: StreamingAudioPersister,
    harness: TakeHarness,
    useVAD: Bool = false,
    modelLease: StreamingModelLease? = nil,
    decodeGate: UninterruptibleGate? = nil,
    speakerLabeler: (any StreamingSpeakerLabeler)? = nil,
    segmentsPerDecode: Int = 1
) async -> AsyncStream<StreamingEvent> {
    var configuration = StreamingRealtimeLoop.Configuration()
    configuration.useVAD = useVAD
    configuration.wantsConfirmedAudio = speakerLabeler != nil
    let loopConfiguration = configuration
    return await session.launch(
        options: TranscriptionOptions(), speakerLabeler: speakerLabeler, persister: persister, modelLease: modelLease
    ) { sink, confirmed in
        StreamingRealtimeLoop(
            configuration: loopConfiguration,
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { ingest in
                    harness.install { buffer in
                        if ingest(buffer) {
                            persister.append(buffer)
                        }
                    }
                },
                stopCapture: {},
                transcribe: { samples, _, _ in
                    await decodeGate?.wait()
                    harness.recordDecode(sampleCount: samples.count)
                    return TranscriptionResult(
                        text: " last words",
                        segments: (0..<segmentsPerDecode).map {
                            TranscriptionSegment(start: Float($0), end: Float($0) + 0.5, text: " last words")
                        },
                        language: "en",
                        timings: TranscriptionTimings()
                    )
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { sink.handlePartial(text: $0) },
            onEnergy: { sink.handleEnergy(last: $0) },
            onConfirmed: { confirmed.yield($0) }
        )
    }
}

/// Stands in for the microphone and the decoder behind `start`, so a take runs the session's own wiring without hardware or weights.
private final class StandInMic: Sendable {
    private struct State {
        var onBuffer: (@Sendable ([Float]) -> Void)?
        var decodedSampleCounts: [Int] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let granted: Bool
    private let holdsDecodes: Bool
    let captureStarted = TestSignal()
    let captureStopped = TestSignal()
    let decodes = Awaitable(0)

    /// `holdsDecodes` parks every decode until its task is cancelled.
    init(granted: Bool = true, holdsDecodes: Bool = false) {
        self.granted = granted
        self.holdsDecodes = holdsDecodes
    }

    func capture(_ source: CaptionSource) -> CaptionCapture {
        .init(
            requestPermission: { [granted] in granted },
            deniedText: FixedFailureText.microphoneNotStarted,
            start: { [self] onBuffer in
                state.withLock { $0.onBuffer = onBuffer }
                captureStarted.fire()
            },
            stop: { [self] in captureStopped.fire() }
        )
    }

    func decoder(_ lease: StreamingModelLease, _ options: TranscriptionOptions) -> StreamingRealtimeLoop.Decoder {
        .init(options: DecodingOptions()) { [self] samples, _, _ in
            state.withLock { $0.decodedSampleCounts.append(samples.count) }
            decodes.increment()
            if holdsDecodes { try await Task.sleep(for: .seconds(3600)) }
            return TranscriptionResult(
                text: " early words",
                segments: [TranscriptionSegment(start: 0, end: Float(samples.count) / 16_000, text: " early words")],
                language: "en",
                timings: TranscriptionTimings()
            )
        }
    }

    var decodedSampleCounts: [Int] { state.withLock { $0.decodedSampleCounts } }

    func push(_ samples: [Float]) {
        let onBuffer = state.withLock { $0.onBuffer }
        onBuffer?(samples)
    }

    func push(seconds: Double, value: Float) {
        push([Float](repeating: value, count: Int(seconds * 16_000)))
    }

    /// A breath of silence first: VAD hears voice against the quietest recent buffer.
    func speak(seconds: Double) {
        push(seconds: 0.1, value: 0)
        push(seconds: seconds, value: 0.5)
    }
}

/// One `read` hands back at most a chunk of the file, so this reads until it has `count` frames or the file ends.
private func firstSamples(_ count: Int, in file: URL) throws -> [Float] {
    let audio = try AVAudioFile(forReading: file)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(count)))
    var samples: [Float] = []
    while samples.count < count {
        try audio.read(into: buffer, frameCount: AVAudioFrameCount(count - samples.count))
        guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
    return samples
}

private func finishedTranscript(of events: AsyncStream<StreamingEvent>) async -> Transcript? {
    var finished: Transcript?
    for await event in events {
        if case .finished(let transcript) = event { finished = transcript }
    }
    return finished
}

@Suite("Ending a live take")
struct StreamingTakeEndingTests {
    private static let tiny = "openai_whisper-tiny"

    private static func seededStore() throws -> ModelStore {
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-streaming-lease-\(UUID().uuidString)"))
        try store.seedInstalledModel(tiny)
        return store
    }

    @Test("a take stopped during the model load returns its lease")
    func stopDuringLoadReturnsTheLease() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let session = StreamingTranscriptionSession(
            modelStore: try Self.seededStore(), modelCache: cache, capture: StandInMic().capture
        )
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to return without the model")
        await gate.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        var finished = false
        for await event in events {
            if case .finished = event { finished = true }
        }
        #expect(finished)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0, "returned by the session, not by the lease's deinit")
    }

    @Test("a take cancelled during the model load returns its lease")
    func cancelDuringLoadReturnsTheLease() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let session = StreamingTranscriptionSession(
            modelStore: try Self.seededStore(), modelCache: cache, capture: StandInMic().capture
        )
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return without the model")
        await gate.open(Self.tiny)

        await #expect(throws: CancellationError.self) { _ = try await starting.value("the start to return") }
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0, "returned by the session, not by the lease's deinit")
    }

    @Test("a start that fails after the borrow returns its lease")
    func failedStartReturnsTheLease() async throws {
        let probe = CacheProbe()
        let cache = StreamingModelCache.probing(probe)
        let session = StreamingTranscriptionSession(
            modelStore: try Self.seededStore(), modelCache: cache, capture: StandInMic().capture
        )

        await #expect(throws: ParolaError.self) {
            _ = try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }
        #expect(probe.loads.value == 1, "the borrow happened before the tokenizer check failed")
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0, "returned by the session, not by the lease's deinit")
    }

    @Test("teardown releases the lease", arguments: [true, false])
    func teardownReleasesTheLease(stopping: Bool) async throws {
        let cache = StreamingModelCache.probing(CacheProbe())
        let lease = try await cache.borrow(Self.tiny, store: try Self.seededStore())
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        defer { try? FileManager.default.removeItem(at: persister.url) }
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness, modelLease: lease)
        await harness.captureStarted.wait("capture to start")
        #expect(await cache.leaseCount(for: Self.tiny) == 1, "the running take holds the model")

        if stopping {
            await session.stop()
        } else {
            await session.cancel()
        }

        for await _ in events {}
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0, "returned by the session, not by the lease's deinit")
    }

    @Test("a start while the last take is still stopping is refused before it borrows")
    func startDuringAStopIsRefused() async throws {
        let probe = CacheProbe()
        let cache = StreamingModelCache.probing(probe)
        let store = try Self.seededStore()
        try store.seedInstalledModel("openai_whisper-base")
        let lease = try await cache.borrow(Self.tiny, store: store)
        let session = StreamingTranscriptionSession(modelStore: store, persistAudio: true, modelCache: cache)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        defer { try? FileManager.default.removeItem(at: persister.url) }
        let harness = TakeHarness()
        let decodeGate = UninterruptibleGate()
        defer { decodeGate.open() }
        let events = await launchTake(
            on: session, persister: persister, harness: harness, modelLease: lease, decodeGate: decodeGate
        )
        await harness.captureStarted.wait("capture to start")
        harness.push([Float](repeating: 0.5, count: 8_000))
        let stopping = GuardedTask { await session.stop() }
        await decodeGate.arrivals.wait(atLeast: 1, "the stop's final decode to start")

        await #expect(throws: ParolaError.self) {
            _ = try await session.start(options: TranscriptionOptions(model: "openai_whisper-base"))
        }
        #expect(probe.loads.value == 1, "the refused start never borrowed")
        #expect(await cache.leaseCount(for: Self.tiny) == 1, "the stopping take still holds its model")

        decodeGate.open()
        _ = try await stopping.value("the stop to finish")
        for await _ in events {}
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("a pause asked for before capture launches holds the audio back", .timeLimit(.minutes(1)))
    func pauseBeforeLaunchIsApplied() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        defer { try? FileManager.default.removeItem(at: persister.url) }
        let harness = TakeHarness()
        await session.setPaused(true)
        let events = await launchTake(on: session, persister: persister, harness: harness)
        await harness.captureStarted.wait("capture to start")
        harness.push([Float](repeating: 0.5, count: 16_000))

        await session.stop()
        for await _ in events {}

        let written = (try? AVAudioFile(forReading: persister.url).length) ?? 0
        #expect(written == 0, "audio reached the file while the take was paused")
    }

    @Test("cancelling a take returns while its speaker labeler is still embedding")
    func cancelDoesNotWaitForTheLabeler() async throws {
        let embedding = TestSignal()
        let gate = TestSignal()
        let labeler = IncrementalSpeakerLabeler { _ in
            embedding.fire()
            await gate.wait("the test to release the embedding")
            return [1, 0]
        }
        let session = StreamingTranscriptionSession(persistAudio: false)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(
            on: session, persister: persister, harness: harness, speakerLabeler: labeler, segmentsPerDecode: 3
        )
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 48_000))
        await embedding.wait("the labeler to start embedding")

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return while the embedding is held")
        #expect(!gate.fired)
        gate.fire()
        for await _ in events {}
    }

    @Test("stopping the capture returns before the tail decode, and the stop that follows still finishes the take")
    func stopCapturingReturnsBeforeTheTail() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        defer { try? FileManager.default.removeItem(at: persister.url) }
        let harness = TakeHarness()
        let decodeGate = UninterruptibleGate()
        defer { decodeGate.open() }
        let events = await launchTake(on: session, persister: persister, harness: harness, decodeGate: decodeGate)
        await harness.captureStarted.wait("capture to start")
        harness.push([Float](repeating: 0.5, count: 8_000))

        let capturing = GuardedTask { await session.stopCapturing() }
        _ = try await capturing.value("the capture to stop while the tail decode is held")
        await decodeGate.arrivals.wait(atLeast: 1, "the tail decode to start")
        let stopping = GuardedTask { await session.stop() }
        decodeGate.open()
        _ = try await stopping.value("the stop to finish")

        let transcript = await finishedTranscript(of: events)
        #expect(transcript?.text.contains("last words") == true)
    }

    @Test("cancelling a take whose capture already stopped ends it without a transcript")
    func cancelAfterStopCapturing() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        await harness.captureStarted.wait("capture to start")
        harness.push([Float](repeating: 0.5, count: 8_000))
        let audio = persister.url

        await session.stopCapturing()
        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return")

        var finished = false
        for await event in events {
            if case .finished = event { finished = true }
        }
        #expect(!finished)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test("cancelling a take skips its final decode, deletes its audio and sends no finished transcript")
    func cancelDiscardsTheTake() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 8_000))
        let audio = persister.url

        await session.cancel()

        var finished = false
        for await event in events {
            if case .finished = event { finished = true }
        }
        #expect(!finished)
        #expect(harness.decodes == 0)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    /// The app keeps a take "starting" until its first event, so a quiet start must still send one.
    @Test("a take's first event comes as soon as capture starts, in silence and before any sound")
    func firstEventArrivesAtCaptureStart() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness, useVAD: true)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        var iterator = events.makeAsyncIterator()

        let first = await iterator.next()
        switch first {
        case .partial?, .voiceActivity?:
            break
        default:
            Issue.record("the first event of a silent start was \(String(describing: first))")
        }
        harness.push([Float](repeating: 0, count: 1_600))
        var heardSilence = false
        while let event = await iterator.next() {
            if case .voiceActivity(active: false) = event { heardSilence = true; break }
        }
        #expect(heardSilence, "silence reports itself as no voice")
        await session.cancel()
    }

    @Test("a take whose file stopped taking writes keeps what landed and says it was cut short")
    func cutShortTakeKeepsItsAudio() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000, failingAfter: 1))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 8_000))
        harness.push([Float](repeating: 0.5, count: 8_000))
        let audio = persister.url
        defer { try? FileManager.default.removeItem(at: audio) }

        await session.stop()

        var finished: Transcript?
        for await event in events {
            if case .finished(let transcript) = event { finished = transcript }
        }
        #expect(finished?.sourceURL == audio)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(await session.audioWasCutShort())
    }

    @Test("a take whose file stops taking writes says so at once, while it still records")
    func writeFailureIsReportedWhileRecording() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let reasons = Awaitable<[String]>([])
        await session.whenWriteFails { reason in reasons.update { $0.append(reason) } }
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000, failingAfter: 1))
        let harness = TakeHarness()
        _ = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 8_000))
        harness.push([Float](repeating: 0.5, count: 8_000))

        await reasons.wait(until: { !$0.isEmpty }, "the write failure to be reported")
        #expect(reasons.value == [FixedFailureText.recordingNotWritten])
        await session.cancel()
    }

    @Test("stopping the same take decodes its tail and keeps the audio")
    func stopKeepsTheTake() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 8_000))
        let audio = persister.url
        defer { try? FileManager.default.removeItem(at: audio) }

        await session.stop()

        var finished: Transcript?
        for await event in events {
            if case .finished(let transcript) = event { finished = transcript }
        }
        #expect(harness.decodes == 1)
        #expect(finished?.segments.map(\.text) == ["last words"])
        #expect(finished?.sourceURL == audio)
        #expect(FileManager.default.fileExists(atPath: audio.path))
    }

    @Test("a paused take keeps neither the sound nor the time of the pause")
    func pausedTakeSkipsThePause() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 16_000))
        await session.setPaused(true)
        harness.push([Float](repeating: 0.5, count: 16_000))
        await session.setPaused(false)
        harness.push([Float](repeating: 0.5, count: 16_000))
        await session.setPaused(true)
        harness.push([Float](repeating: 0.5, count: 16_000))
        await session.setPaused(false)
        harness.push([Float](repeating: 0.5, count: 16_000))
        let audio = persister.url
        defer { try? FileManager.default.removeItem(at: audio) }

        await session.stop()

        for await _ in events {}
        #expect(try AVAudioFile(forReading: audio).length == 48_000)
        #expect(harness.lastDecodeSampleCount == 48_000)
    }

    @Test("a buffer the text took is always written, even one that reaches the file as a pause lands")
    func fileNeverSecondGuessesTheText() async throws {
        let session = StreamingTranscriptionSession(persistAudio: true)
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        let harness = TakeHarness()
        let events = await launchTake(on: session, persister: persister, harness: harness)
        let installedWait = await eventually { harness.installed }
        #expect(installedWait)
        harness.push([Float](repeating: 0.5, count: 16_000))
        await session.setPaused(true)
        persister.append([Float](repeating: 0.5, count: 1_600))
        await session.setPaused(false)
        harness.push([Float](repeating: 0.5, count: 16_000))
        let audio = persister.url
        defer { try? FileManager.default.removeItem(at: audio) }

        await session.stop()

        for await _ in events {}
        #expect(try AVAudioFile(forReading: audio).length == 33_600)
    }
}

@Suite("Capturing while the model loads")
struct StreamingCaptureFirstTests {
    private struct ModelLoadFailure: Error {}

    private static let tiny = "openai_whisper-tiny"

    private static func session(
        cache: StreamingModelCache,
        mic: StandInMic,
        persistAudio: Bool = false,
        waitsForModelOnStop: Bool = false,
        clock: any Clock<Duration> = ContinuousClock(),
        fetchModel: StreamingTranscriptionSession.FetchModel? = nil
    ) throws -> StreamingTranscriptionSession {
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-capture-first-\(UUID().uuidString)"))
        try store.seedInstalledModel(tiny)
        return StreamingTranscriptionSession(
            modelStore: store, persistAudio: persistAudio, waitsForModelOnStop: waitsForModelOnStop, modelCache: cache,
            capture: mic.capture, makeDecoder: mic.decoder, fetchModel: fetchModel, clock: clock
        )
    }

    @Test("a take whose model isn't downloaded records from the first word, and what was said during the download is transcribed")
    func recordsDuringTheDownload() async throws {
        let cache = StreamingModelCache.probing(CacheProbe())
        let mic = StandInMic()
        let download = LoadGate()
        let downloads = Awaitable(0)
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true) { name, _ in
            downloads.increment()
            await download.wait(name)
        }
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await downloads.wait(atLeast: 1, "the download to start")
        #expect(mic.captureStarted.fired, "the microphone is up while the model downloads")

        mic.speak(seconds: 2)
        #expect(session.levelMeter.firstReadingAt != nil, "the take is heard, so it shows as recording, before the download ends")
        #expect(mic.decodes.value == 0)
        let audio = try #require(await session.recordingAudioURL())
        await download.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        await mic.decodes.wait(atLeast: 1, "the audio from the download to decode")
        #expect(mic.decodedSampleCounts.first == 33_600, "the first decode gets everything said during the download")
        await session.stop()
        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.map(\.text) == ["early words"])
        #expect(try AVAudioFile(forReading: audio).length == 33_600)
        #expect(!session.backlog.droppedAudio, "a take that kept everything for the decode needs no pass over its file")
        try? FileManager.default.removeItem(at: audio)
    }

    @Test("a take that outlasts the minute held for its downloading model says it dropped audio, and its file keeps all of it")
    func longDownloadDropsHeldAudio() async throws {
        let mic = StandInMic()
        let download = LoadGate()
        let downloads = Awaitable(0)
        let session = try Self.session(cache: .probing(CacheProbe()), mic: mic, persistAudio: true) { name, _ in
            downloads.increment()
            await download.wait(name)
        }
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await downloads.wait(atLeast: 1, "the download to start")
        let audio = try #require(await session.recordingAudioURL())
        defer { try? FileManager.default.removeItem(at: audio) }

        mic.speak(seconds: 60)
        #expect(!session.backlog.droppedAudio, "a minute is still held whole")
        mic.speak(seconds: 6)
        #expect(session.backlog.droppedAudio)
        await download.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        await mic.decodes.wait(atLeast: 1, "the held audio to decode")
        #expect(mic.decodedSampleCounts.first == 960_000, "the decode gets the newest minute")
        await session.stop()
        _ = await finishedTranscript(of: events)
        #expect(try AVAudioFile(forReading: audio).length == 1_059_200)
        #expect(session.backlog.heardSeconds == 66.2, "the take's clock runs with its file, whatever the decodes dropped")
    }

    @Test("a finished live take lasts as long as its file, not until its last words")
    func durationIsTheFileLength() async throws {
        let persister = try #require(StreamingAudioPersister(sampleRate: 16_000))
        defer { try? FileManager.default.removeItem(at: persister.url) }
        persister.append([Float](repeating: 0, count: 130_880))
        let url = try #require(await persister.finish())
        let segment = TranscriptSegment(id: 0, start: 1, end: 5, text: "hello there")

        let finished = await StreamingTranscriptionSession.finishedTake(
            segments: [segment], options: nil, modelName: Self.tiny, audioURL: url
        )
        #expect(finished.durationSeconds == 8.18)
    }

    @Test("a take whose model can't download records on until it is stopped, then keeps its audio and tells why")
    func failedDownloadKeepsRecording() async throws {
        let mic = StandInMic()
        let failures = Awaitable(0)
        let offline = ParolaError.modelDownloadFailed(Self.tiny, underlying: FixedFailureText.downloadOffline)
        let session = try Self.session(cache: .probing(CacheProbe()), mic: mic, persistAudio: true) { _, _ in
            failures.increment()
            throw offline
        }
        let told = Awaitable(0)
        await session.whenDownloadFails { told.increment() }
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await failures.wait(atLeast: 1, "the download to fail")
        await told.wait(atLeast: 1, "the take to say that its model is missing")

        mic.speak(seconds: 1)
        #expect(!mic.captureStopped.fired, "the failed download leaves the take recording")
        let audio = try #require(await session.recordingAudioURL())
        await session.stop()

        do {
            _ = try await starting.value("the start to return")
            Issue.record("the start returned a stream for a take whose model never downloaded")
        } catch ParolaError.modelDownloadFailed(_, let underlying) {
            #expect(underlying == FixedFailureText.downloadOffline)
        }
        #expect(await session.recordingAudioURL() == audio)
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
        try? FileManager.default.removeItem(at: audio)
    }

    @Test("a take whose model isn't wanted records on and finishes with its audio and no model")
    func declinedModelKeepsRecording() async throws {
        let mic = StandInMic()
        let fetches = Awaitable(0)
        let asked = Awaitable(0)
        let session = try Self.session(cache: .probing(CacheProbe()), mic: mic, persistAudio: true) { _, _ in fetches.increment() }
        await session.askBeforeModel {
            asked.increment()
            return false
        }
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await asked.wait(atLeast: 1, "the take to ask for its model")

        mic.speak(seconds: 1)
        #expect(!mic.captureStopped.fired, "a no leaves the take recording")
        await session.stop()

        var finished: Transcript?
        for await event in try #require(try await starting.value("the start to return")) {
            if case .finished(let transcript) = event { finished = transcript }
        }
        let audio = try #require(finished?.sourceURL)
        #expect(finished?.modelName == "")
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
        #expect(fetches.value == 0)
        try? FileManager.default.removeItem(at: audio)
    }

    @Test("audio captured before the model is ready is transcribed once it loads")
    func earlyAudioIsTranscribed() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        mic.speak(seconds: 2)
        #expect(mic.decodes.value == 0, "nothing decodes before the model is in")
        await gate.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        await mic.decodes.wait(atLeast: 1, "the early audio to decode")
        #expect(mic.decodedSampleCounts.first == 33_600, "the first decode gets everything said during the load")
        await session.stop()

        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.map(\.text) == ["early words"])
        #expect(finished?.segments.first?.start == 0)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("capture starts before the model finishes loading")
    func captureStartsFirst() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let mic = StandInMic()
        let captureUpAtLoad = Awaitable<Bool?>(nil)
        let cache = StreamingModelCache(loader: { name, _, _ in
            captureUpAtLoad.update { $0 = mic.captureStarted.fired }
            probe.loads.increment()
            await gate.wait(name)
            return try await StreamingModelCache.makeUnloadedKit()
        })
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        #expect(captureUpAtLoad.value == true, "the microphone was up before the load began")
        #expect(mic.captureStarted.fired)
        #expect(!mic.captureStopped.fired)
        #expect(!starting.isFinished, "the start waits for the model")

        await gate.open(Self.tiny)
        let events = try #require(try await starting.value("the start to return"))
        await session.stop()
        for await _ in events {}
        #expect(mic.captureStopped.fired)
    }

    @Test("a denied microphone never loads a model")
    func deniedMicrophoneLoadsNothing() async throws {
        let probe = CacheProbe()
        let cache = StreamingModelCache.probing(probe)
        let mic = StandInMic(granted: false)
        let session = try Self.session(cache: cache, mic: mic)

        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await #expect(throws: StreamingCaptureFailed(text: FixedFailureText.microphoneNotStarted), "the denial fails the start itself") {
            _ = try await starting.value("the start to return")
        }

        #expect(probe.loads.value == 0)
        #expect(!mic.captureStarted.fired)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("stop during the model load releases the lease and stops capture")
    func stopDuringLoadReleasesAndStops() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)

        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to return without the model")

        #expect(mic.captureStopped.fired)
        #expect(await cache.leaseCount(for: Self.tiny) == 0, "the borrow in flight was given back by the time stop returned")
        let events = try #require(try await starting.value("the start to return"))
        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.isEmpty == true, "what was buffered is dropped, not decoded")
        #expect(mic.decodes.value == 0)

        #expect(await cache.droppedLeases == 0)
        await gate.open(Self.tiny)
    }

    @Test("a take stopped during the model load waits for the model and lands with the words it buffered")
    func stoppedTakeWaitsForItsModel() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 2)

        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")
        #expect(!stopping.isFinished, "the stop waits for the model")
        #expect(mic.decodes.value == 0)
        await gate.open(Self.tiny)
        _ = try await stopping.value("the stop to finish once the model is in")

        let events = try #require(try await starting.value("the start to return"))
        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.map(\.text) == ["early words"])
        #expect(mic.decodedSampleCounts == [33_600], "one flush decodes everything said before the stop")
        let audio = try #require(finished?.sourceURL)
        defer { try? FileManager.default.removeItem(at: audio) }
        #expect(try AVAudioFile(forReading: audio).length == 33_600)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0)
    }

    @Test("a take cancelled during the model load still ends at once and deletes its audio")
    func cancelledTakeEndsAtOnce() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return without the model")

        await #expect(throws: CancellationError.self) { _ = try await starting.value("the start to return") }
        #expect(mic.captureStopped.fired)
        #expect(mic.decodes.value == 0)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0)
        await gate.open(Self.tiny)
    }

    @Test("a take that loads normally keeps the audio from before the model at the start of its file")
    func normalTakeFileStartsBeforeTheModel() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        let early = (0..<16_000).map { Float($0) / 32_000 }
        mic.push(early)

        await gate.open(Self.tiny)
        let events = try #require(try await starting.value("the start to return"))
        mic.push(seconds: 1, value: 0.25)
        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to finish")

        let finished = await finishedTranscript(of: events)
        let audio = try #require(finished?.sourceURL)
        defer { try? FileManager.default.removeItem(at: audio) }
        #expect(try AVAudioFile(forReading: audio).length == 32_000)
        #expect(try firstSamples(16_000, in: audio) == early)
    }

    @Test("a pause during the model load keeps the paused audio out of the buffer and the file")
    func pauseDuringLoad() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        mic.speak(seconds: 1)
        await session.setPaused(true)
        mic.push(seconds: 1, value: 0.5)
        await session.setPaused(false)
        mic.push(seconds: 1, value: 0.5)
        await gate.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        await mic.decodes.wait(atLeast: 1, "the held audio to decode")
        #expect(mic.decodedSampleCounts.first == 33_600)
        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to finish")
        let finished = await finishedTranscript(of: events)
        let audio = try #require(finished?.sourceURL)
        defer { try? FileManager.default.removeItem(at: audio) }
        #expect(try AVAudioFile(forReading: audio).length == 33_600)
    }

    @Test("the level meter moves while the model loads")
    func meterMovesDuringLoad() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        #expect(session.levelMeter.firstReadingAt == nil)

        mic.push(seconds: 0.1, value: 0.5)

        #expect(session.levelMeter.firstReadingAt != nil)
        #expect(session.levelMeter.level > 0)
        #expect(!starting.isFinished, "the model is still loading")
        await gate.open(Self.tiny)
        let events = try #require(try await starting.value("the start to return"))
        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to finish")
        for await _ in events {}
    }

    @Test("a cancel while a stopped take waits for its model discards the take and returns at once")
    func cancelReachesAWaitingStop() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())
        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return without the model")

        _ = try await stopping.value("the stop to end with the cancel")
        await #expect(throws: CancellationError.self) { _ = try await starting.value("the start to return") }
        #expect(!FileManager.default.fileExists(atPath: audio.path), "a cancel after a stop discards, as a plain cancel does")
        #expect(mic.decodes.value == 0)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        await gate.open(Self.tiny)
    }

    @Test("a start cancelled while its stopped take waits for the model discards the take")
    func cancelledStartReachesAWaitingStop() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())
        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")

        starting.cancel()

        await #expect(throws: CancellationError.self) { _ = try await starting.value("the start to return") }
        _ = try await stopping.value("the stop to end with the cancelled start")
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        await gate.open(Self.tiny)
    }

    @Test("a stopped take whose model never loads ends at the limit with its audio and no words")
    func stoppedTakeGivesUpOnAStalledModel() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let clock = TestClock()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true, clock: clock)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let stopping = GuardedTask { await session.stop() }
        await clock.waitForSleeper()

        clock.advance(by: .seconds(119))
        #expect(!stopping.isFinished, "still within the wait")
        clock.advance(by: .seconds(1))
        _ = try await stopping.value("the stop to give up on the model")

        let events = try #require(try await starting.value("the start to return"))
        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.isEmpty == true)
        #expect(finished?.modelName == "", "no model ran on it, so it is not transcribed rather than empty of speech")
        let audio = try #require(finished?.sourceURL, "the take keeps its audio")
        defer { try? FileManager.default.removeItem(at: audio) }
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
        #expect(mic.decodes.value == 0)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await cache.droppedLeases == 0)
        await gate.open(Self.tiny)
    }

    @Test("a cancel during a stopped take's final decode discards the take")
    func cancelDuringTheFinalDecodeDiscards() async throws {
        let cache = StreamingModelCache.probing(CacheProbe())
        let mic = StandInMic(holdsDecodes: true)
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        let events = try #require(try await starting.value("the start to return"))
        mic.speak(seconds: 0.8)
        let audio = try #require(await transcriber.recordingAudioURL())
        let stopping = GuardedTask { await session.stop() }
        await mic.decodes.wait(atLeast: 1, "the stop's final decode to start")

        let cancelling = GuardedTask { await session.cancel() }
        _ = try await cancelling.value("the cancel to return")
        _ = try await stopping.value("the stop to end with the cancel")

        var finished = false
        for await event in events {
            if case .finished = event { finished = true }
        }
        #expect(!finished, "a cancelled take sends no finished transcript")
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("a session asked to wait for its model on stop keeps every word without keeping audio")
    func waitingStopWithoutAudio() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, waitsForModelOnStop: true)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 2)

        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")
        await gate.open(Self.tiny)
        _ = try await stopping.value("the stop to finish once the model is in")

        let events = try #require(try await starting.value("the start to return"))
        let finished = await finishedTranscript(of: events)
        #expect(finished?.segments.map(\.text) == ["early words"])
        #expect(finished?.sourceURL == nil)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("a start cancelled during the model load stops capture and returns its lease")
    func cancelledStartStopsCapture() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        starting.cancel()

        await #expect(throws: CancellationError.self) { _ = try await starting.value("the start to return") }
        #expect(mic.captureStopped.fired)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        await gate.open(Self.tiny)
    }

    private static func failingCache(gate: LoadGate, loads: Awaitable<Int>) -> StreamingModelCache {
        StreamingModelCache(loader: { name, _, _ in
            loads.increment()
            await gate.wait(name)
            throw ModelLoadFailure()
        })
    }

    @Test("a model load failure after capture started stops capture, reports the failure and keeps the take's audio")
    func loadFailureStopsCapture() async throws {
        let gate = LoadGate()
        let loads = Awaitable(0)
        let cache = Self.failingCache(gate: gate, loads: loads)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        // Through the protocol, as the app asks: on the concrete actor an async call picks the extension's nil default.
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())
        defer { try? FileManager.default.removeItem(at: audio) }

        await gate.open(Self.tiny)

        await #expect(throws: ModelLoadFailure.self) { _ = try await starting.value("the start to fail") }
        #expect(mic.captureStopped.fired)
        #expect(mic.decodes.value == 0)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
        #expect(await transcriber.recordingAudioURL() == audio, "the failure leaves the file where the caller can find it")
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
    }

    @Test("a take stopped while its model then fails to load keeps its audio and still reports the failure")
    func stopThenLoadFailureKeepsAudio() async throws {
        let gate = LoadGate()
        let loads = Awaitable(0)
        let cache = Self.failingCache(gate: gate, loads: loads)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())
        defer { try? FileManager.default.removeItem(at: audio) }

        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")
        await gate.open(Self.tiny)
        _ = try await stopping.value("the stop to finish once the load fails")

        await #expect(throws: ModelLoadFailure.self) { _ = try await starting.value("the start to fail") }
        #expect(await transcriber.recordingAudioURL() == audio)
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("a start fails only once the waiting stop has finalized the audio")
    func loadFailureAfterStopThrowsOnlyOnceTheAudioIsFinal() async throws {
        let gate = LoadGate()
        let loads = Awaitable(0)
        let cache = Self.failingCache(gate: gate, loads: loads)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic, persistAudio: true)
        let transcriber: any StreamingTranscriber = session
        let held = TestSignal()
        let finalizing = LoadGate()
        await session.setBeforeKeepingFailedAudio {
            held.fire()
            await finalizing.wait("finalize")
        }
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await loads.wait(atLeast: 1, "the model load to start")
        mic.speak(seconds: 1)
        let audio = try #require(await transcriber.recordingAudioURL())
        defer { try? FileManager.default.removeItem(at: audio) }
        let stopping = GuardedTask { await session.stop() }
        await mic.captureStopped.wait("capture to stop at once")
        await gate.open(Self.tiny)
        await held.wait("the stop to reach the point before it finalizes the audio")

        for _ in 0..<500 { await Task.yield() }
        #expect(!starting.isFinished, "start must not throw before the stop has finalized the audio")

        await finalizing.open("finalize")
        await #expect(throws: ModelLoadFailure.self) { _ = try await starting.value("the start to fail") }
        #expect(try AVAudioFile(forReading: audio).length == 17_600)
        #expect(await transcriber.recordingAudioURL() == audio)
        _ = try await stopping.value("the stop to finish")
    }

    @Test("the pre-model buffer keeps at most 60 s")
    func preModelBufferIsBounded() async throws {
        let probe = CacheProbe()
        let gate = LoadGate()
        let cache = StreamingModelCache.probing(probe, gate: gate)
        let mic = StandInMic()
        let session = try Self.session(cache: cache, mic: mic)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.loads.wait(atLeast: 1, "the model load to start")

        mic.push(seconds: 0.1, value: 0)
        for _ in 0..<70 { mic.push(seconds: 1, value: 0.5) }
        await gate.open(Self.tiny)

        let events = try #require(try await starting.value("the start to return"))
        await mic.decodes.wait(atLeast: 1, "the held audio to decode")
        #expect(mic.decodedSampleCounts.first == 60 * 16_000)
        await session.stop()

        let finished = await finishedTranscript(of: events)
        let start = try #require(finished?.segments.first?.start)
        #expect(abs(start - 10.1) < 0.001, "timestamps still count from the first buffer the microphone gave")
    }
}

@Suite("Streaming session event translation")
struct StreamingTranscriptionSessionTests {
    @Test("a finished take is stamped with the language its text reads as, not \"auto\"")
    func finalLanguageFollowsTheText() {
        let segments = [
            TranscriptSegment(id: 0, start: 0, end: 2, text: "Buongiorno a tutti, oggi parliamo della distinta base."),
            TranscriptSegment(id: 1, start: 2, end: 4, text: "I componenti sono stati ordinati al magazzino."),
        ]
        var pinned = TranscriptionOptions()
        pinned.language = "en"

        #expect(StreamingTranscriptionSession.finalLanguage(for: segments, options: pinned) == "en")
        #expect(StreamingTranscriptionSession.finalLanguage(for: segments, options: nil) == "it")
        #expect(StreamingTranscriptionSession.finalLanguage(for: [], options: nil) == "auto")
    }

    @Test("voice activity is silent until the buffer has at least one energy sample")
    func voiceActivityWaitsForFirstSample() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handleEnergy(last: nil)
        cont.finish()

        var voiceEvents: [Bool] = []
        for await event in stream {
            if case .voiceActivity(let active) = event { voiceEvents.append(active) }
        }
        #expect(voiceEvents.isEmpty)
    }

    @Test("voice activity flips once when energy crosses the threshold")
    func voiceActivityFlipsOnce() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handleEnergy(last: 0.01)
        sink.handleEnergy(last: 0.5)
        sink.handleEnergy(last: 0.9)
        cont.finish()

        var voiceEvents: [Bool] = []
        for await event in stream {
            if case .voiceActivity(let active) = event { voiceEvents.append(active) }
        }
        #expect(voiceEvents == [false, true])
    }

    @Test("voice activity flips back to false after dropping below the threshold")
    func voiceActivityFlipsBoth() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handleEnergy(last: 0.5)
        sink.handleEnergy(last: 0.5)
        sink.handleEnergy(last: 0.01)
        sink.handleEnergy(last: 0.2)
        cont.finish()

        var voiceEvents: [Bool] = []
        for await event in stream {
            if case .voiceActivity(let active) = event { voiceEvents.append(active) }
        }
        #expect(voiceEvents == [true, false, true])
    }

    @Test("voice activity drops duplicate readings on the same side of the threshold")
    func voiceActivityDedupesOnSameSide() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handleEnergy(last: 0.4)
        sink.handleEnergy(last: 0.6)
        sink.handleEnergy(last: 0.7)
        cont.finish()

        var voiceEvents: [Bool] = []
        for await event in stream {
            if case .voiceActivity(let active) = event { voiceEvents.append(active) }
        }
        #expect(voiceEvents == [true])
    }

    @Test("partial text only fires when it changes")
    func partialDeduped() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handlePartial(text: "hello")
        sink.handlePartial(text: "hello")
        sink.handlePartial(text: "hello world")
        cont.finish()

        var partials: [String] = []
        for await event in stream {
            if case .partial(let t) = event { partials.append(t) }
        }
        #expect(partials == ["hello", "hello world"])
    }

    @Test("empty partial text never emits an event")
    func emptyPartialIgnored() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handlePartial(text: "")
        cont.finish()

        var partials: [String] = []
        for await event in stream {
            if case .partial(let t) = event { partials.append(t) }
        }
        #expect(partials.isEmpty)
    }

    @Test("partial that becomes empty after first non-empty stays unreported")
    func partialBecomingEmptyEmitsNothing() async {
        let (stream, cont) = AsyncStream<StreamingEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let sink = EventSink(continuation: cont)
        sink.handlePartial(text: "hello")
        sink.handlePartial(text: "")
        sink.handlePartial(text: "")
        cont.finish()

        var partials: [String] = []
        for await event in stream {
            if case .partial(let t) = event { partials.append(t) }
        }
        #expect(partials == ["hello"])
    }

    @Test("stop is a no-op when nothing was started, leaves the session untouched")
    func stopWithoutStartIsNoop() async {
        let session = StreamingTranscriptionSession()
        await session.stop()
        #expect(await session.recordingAudioURL() == nil)
    }

    @Test("the labeler receives the padded per-segment slice of the batch audio")
    func labelerGetsSegmentWindow() async {
        let sampleRate = 16_000
        let session = StreamingTranscriptionSession()
        let labeler = RecordingLabeler(result: "Speaker 1")
        let ramp = (0..<(5 * sampleRate)).map { Float($0) }
        let batch = ConfirmedAudioBatch(segments: [], audioWindow: ramp, windowStartSeconds: 1.0)
        let segment = TranscriptSegment(id: 0, start: 2.0, end: 4.0, text: "hi")

        let label = await session.labelSpeaker(for: segment, in: batch, with: labeler)
        #expect(label == "Speaker 1")
        let call = labeler.calls.first
        #expect(labeler.calls.count == 1)
        #expect(call?.windowStartTime == 1.8)
        #expect(call?.samples == Array(ramp[(4 * sampleRate / 5)..<(16 * sampleRate / 5)]))
        #expect(call?.sampleRate == Double(sampleRate))
    }

    @Test("the segment window is clamped to the batch audio bounds")
    func labelerWindowClampedToBatch() async {
        let sampleRate = 16_000
        let session = StreamingTranscriptionSession()
        let labeler = RecordingLabeler(result: "Speaker 2")
        let ramp = (0..<(2 * sampleRate)).map { Float($0) }
        let batch = ConfirmedAudioBatch(segments: [], audioWindow: ramp, windowStartSeconds: 10.0)
        let segment = TranscriptSegment(id: 0, start: 9.0, end: 13.0, text: "hi")

        let label = await session.labelSpeaker(for: segment, in: batch, with: labeler)
        #expect(label == "Speaker 2")
        let call = labeler.calls.first
        #expect(call?.windowStartTime == 10.0)
        #expect(call?.samples == ramp)
    }

    @Test("a batch without audio never reaches the labeler")
    func emptyBatchAudioSkipsLabeler() async {
        let session = StreamingTranscriptionSession()
        let labeler = RecordingLabeler(result: "Speaker 1")
        let batch = ConfirmedAudioBatch(segments: [], audioWindow: [], windowStartSeconds: 0)
        let segment = TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")

        let label = await session.labelSpeaker(for: segment, in: batch, with: labeler)
        #expect(label == nil)
        #expect(labeler.calls.isEmpty)
    }

    @Test("a segment outside the batch window is left unlabeled")
    func segmentOutsideBatchSkipsLabeler() async {
        let sampleRate = 16_000
        let session = StreamingTranscriptionSession()
        let labeler = RecordingLabeler(result: "Speaker 1")
        let batch = ConfirmedAudioBatch(
            segments: [],
            audioWindow: [Float](repeating: 0, count: sampleRate),
            windowStartSeconds: 0
        )
        let segment = TranscriptSegment(id: 0, start: 5.0, end: 6.0, text: "hi")

        let label = await session.labelSpeaker(for: segment, in: batch, with: labeler)
        #expect(label == nil)
        #expect(labeler.calls.isEmpty)
    }
}

/// A capture the test scripts: what it was asked, whether it is up, and an optional start that waits on a gate.
private final class ScriptedCapture: Sendable {
    private struct State {
        var sources: [CaptionSource] = []
        var running = false
        var startCalls = 0
        var stopCalls = 0
        var interrupts = 0
        var endHandler: (@Sendable (String) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let granted: Bool
    private let startGate: UninterruptibleGate?
    let deniedText: String

    init(granted: Bool = true, deniedText: String = "denied for the test", startGate: UninterruptibleGate? = nil) {
        self.granted = granted
        self.deniedText = deniedText
        self.startGate = startGate
    }

    var sources: [CaptionSource] { state.withLock { $0.sources } }
    var running: Bool { state.withLock { $0.running } }
    var startCalls: Int { state.withLock { $0.startCalls } }
    var stopCalls: Int { state.withLock { $0.stopCalls } }
    var interrupts: Int { state.withLock { $0.interrupts } }

    func end(_ text: String) {
        state.withLock { $0.endHandler }?(text)
    }

    func capture(_ source: CaptionSource) -> CaptionCapture {
        state.withLock { $0.sources.append(source) }
        return CaptionCapture(
            requestPermission: { [granted] in granted },
            deniedText: deniedText,
            start: { [self] _ in
                state.withLock { $0.startCalls += 1 }
                await startGate?.wait()
                state.withLock { $0.running = true }
            },
            stop: { [self] in state.withLock { $0.running = false; $0.stopCalls += 1 } },
            interruptStart: { [self] in state.withLock { $0.interrupts += 1 } },
            whenEnded: { [self] handler in state.withLock { $0.endHandler = handler } }
        )
    }
}

@Suite("Caption sources in a session")
struct StreamingSessionSourceTests {
    private static let tiny = "openai_whisper-tiny"

    private static func session(
        source: CaptionSource, capture: @escaping @Sendable (CaptionSource) -> CaptionCapture, cache: StreamingModelCache
    ) throws -> StreamingTranscriptionSession {
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-source-\(UUID().uuidString)"))
        try store.seedInstalledModel(tiny)
        return StreamingTranscriptionSession(
            modelStore: store, source: source, modelCache: cache, capture: capture,
            makeDecoder: StandInMic().decoder
        )
    }

    @Test("each source asks for its own capture")
    func routesEachSource() async throws {
        let sources: [CaptionSource] = [.microphone(deviceUID: "usb"), .systemAudio, .app(bundleID: "us.zoom.xos")]
        for source in sources {
            let scripted = ScriptedCapture()
            let cache = StreamingModelCache.probing(CacheProbe())
            let session = try Self.session(source: source, capture: scripted.capture, cache: cache)
            let events = try #require(try await GuardedTask {
                try await session.start(options: TranscriptionOptions(model: Self.tiny))
            }.value("the start to return"))
            #expect(scripted.sources == [source])
            #expect(scripted.running)
            await session.stop()
            for await _ in events {}
            #expect(!scripted.running)
        }
    }

    @Test("a capture that ends by itself fails the session with its sentence and stops the capture", .timeLimit(.minutes(1)))
    func captureEndFailsTheSession() async throws {
        let scripted = ScriptedCapture()
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(source: .systemAudio, capture: scripted.capture, cache: cache)
        let events = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))
        scripted.end(FixedFailureText.systemAudioStopped)
        scripted.end(FixedFailureText.systemAudioStopped)
        var failures: [String] = []
        for await event in events {
            if case .failed(let text) = event { failures.append(text) }
        }
        #expect(failures == [FixedFailureText.systemAudioStopped])
        #expect(!scripted.running)
    }

    @Test("an end that arrives after a stop adds no failure", .timeLimit(.minutes(1)))
    func captureEndAfterStop() async throws {
        let scripted = ScriptedCapture()
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(source: .app(bundleID: "us.zoom.xos"), capture: scripted.capture, cache: cache)
        let events = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))
        await session.stop()
        scripted.end(FixedFailureText.appQuit("us.zoom.xos"))
        var failed = false
        for await event in events {
            if case .failed = event { failed = true }
        }
        #expect(!failed)
    }

    @Test("a new session after an end captures again", .timeLimit(.minutes(1)))
    func restartAfterEnd() async throws {
        let scripted = ScriptedCapture()
        let cache = StreamingModelCache.probing(CacheProbe())
        for _ in 0..<2 {
            let session = try Self.session(source: .systemAudio, capture: scripted.capture, cache: cache)
            let events = try #require(try await GuardedTask {
                try await session.start(options: TranscriptionOptions(model: Self.tiny))
            }.value("the start to return"))
            scripted.end(FixedFailureText.systemAudioStopped)
            for await _ in events {}
        }
        #expect(scripted.startCalls == 2)
    }

    @Test("a refused capture fails with the source's own text and never starts")
    func deniedUsesTheSourceText() async throws {
        let scripted = ScriptedCapture(granted: false, deniedText: FixedFailureText.systemAudioNotAllowed)
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(source: .systemAudio, capture: scripted.capture, cache: cache)
        await #expect(throws: StreamingCaptureFailed(text: FixedFailureText.systemAudioNotAllowed)) {
            _ = try await GuardedTask {
                try await session.start(options: TranscriptionOptions(model: Self.tiny))
            }.value("the start to return")
        }
        #expect(scripted.startCalls == 0)
    }

    @Test("a microphone that never comes up fails the start itself with its sentence, so nothing shows it as listening")
    func captureThatNeverStartsFailsTheStart() async throws {
        let failing = CaptionCapture(
            requestPermission: { true }, deniedText: FixedFailureText.microphoneNotStarted,
            start: { _ in throw MicrophoneUnavailable(.noSignal) }, stop: {}
        )
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(source: .microphone(deviceUID: nil), capture: { _ in failing }, cache: cache)
        await #expect(throws: StreamingCaptureFailed(text: FixedFailureText.microphoneSilent)) {
            _ = try await GuardedTask {
                try await session.start(options: TranscriptionOptions(model: Self.tiny))
            }.value("the start to return")
        }
        #expect(await cache.leaseCount(for: Self.tiny) == 0)
    }

    @Test("a stop that lands while the capture is starting leaves nothing running")
    func stopDuringAsyncStart() async throws {
        let gate = UninterruptibleGate()
        let scripted = ScriptedCapture(startGate: gate)
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(source: .systemAudio, capture: scripted.capture, cache: cache)
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await gate.arrivals.wait(atLeast: 1, "the capture to begin starting")

        let stopping = GuardedTask { await session.stop() }
        await pollUntil("the stop to reach the capture's start") { scripted.interrupts >= 1 }
        #expect(scripted.stopCalls == 0, "the capture is not stopped under its own start")
        gate.open()
        _ = try await stopping.value("the stop to return")
        let events = try #require(try await starting.value("the start to return"))
        for await _ in events {}

        #expect(!scripted.running, "the capture that came up after the stop was stopped")
        #expect(scripted.stopCalls >= 1)
    }

    #if os(macOS)
    @Test("a microphone that stops for good mid-take fails the live take with its sentence", .timeLimit(.minutes(1)))
    func lostMicrophoneFailsTheTake() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let capture = CaptionCapture.microphone(requestPermission: { true }) { sink in
            MicAudioSource(
                deviceUID: nil, filePrefix: "", fileURL: nil, sink: sink, captureMute: nil, hardware: hardware.hardware,
                watch: MicWatch(clock: clock)
            )
        }
        let session = try Self.session(
            source: .microphone(deviceUID: nil), capture: { _ in capture }, cache: StreamingModelCache.probing(CacheProbe())
        )
        let events = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))

        let failure = Awaitable<String?>(nil)
        let reading = Task {
            for await event in events {
                if case .failed(let text) = event { failure.update { $0 = text } }
            }
        }
        // A mic that never sends gets a first-buffer wait per start and the restart budget before the take fails.
        await drive(clock, "the take to fail") { failure.value != nil }
        await reading.value
        #expect(failure.value == FixedFailureText.microphoneStoppedSending)
        await pollUntil("every engine to be stopped") { hardware.engines.allSatisfy { !$0.isRunning } }
    }

    @Test("a live take's microphone moves to another input through its session, and the take runs on", .timeLimit(.minutes(1)))
    func liveTakeSwitchesItsMicrophone() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.addDevice("usb", format: AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!, name: "USB Mic")
        let capture = CaptionCapture.microphone(requestPermission: { true }) { sink in
            MicAudioSource(
                deviceUID: nil, filePrefix: "", fileURL: nil, sink: sink, captureMute: nil, hardware: hardware.hardware,
                watch: MicWatch(clock: clock)
            )
        }
        let session = try Self.session(
            source: .microphone(deviceUID: nil), capture: { _ in capture }, cache: StreamingModelCache.probing(CacheProbe())
        )
        let events = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))
        let failure = Awaitable<String?>(nil)
        let reading = Task {
            for await event in events {
                if case .failed(let text) = event { failure.update { $0 = text } }
            }
        }
        await pollUntil("the microphone to come up") { hardware.latest?.isRunning == true }
        let first = try #require(hardware.latest)
        await pollUntil("the take to hear it") {
            first.deliver(first.tone())
            return session.levelMeter.lastReadingAt != nil
        }

        let answer = Awaitable<MicSwitchOutcome?>(nil)
        let switching = Task {
            let outcome = await session.switchInput(to: "usb")
            answer.update { $0 = outcome }
        }
        await drive(clock, feed: { if let latest = hardware.latest, latest !== first { latest.deliver(latest.tone()) } }, "the switch") {
            answer.value != nil
        }
        await switching.value
        #expect(answer.value == .switched(to: "USB Mic"))
        #expect(!first.isRunning)
        #expect(failure.value == nil, "the take carries on")
        await session.cancel()
        await reading.value
    }
    #endif

    #if os(macOS)
    @Test("speech heard in 10 ms buffers still gets its tail decoded after it ends")
    func tenMillisecondBuffersDecodeTheTail() async throws {
        let pushable = PushableSource()
        let mic = StandInMic()
        let cache = StreamingModelCache.probing(CacheProbe())
        let store = ModelStore(modelsDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-rechunk-\(UUID().uuidString)"))
        try store.seedInstalledModel(Self.tiny)
        let session = StreamingTranscriptionSession(
            modelStore: store, source: .systemAudio, modelCache: cache,
            capture: { CaptionCapture.external($0, environment: pushable.environment) },
            makeDecoder: mic.decoder
        )
        _ = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))

        func feed(seconds: Double, value: Float) {
            for _ in 0..<Int(seconds * 100) { pushable.push([Float](repeating: value, count: 160)) }
        }
        feed(seconds: 0.2, value: 0)
        feed(seconds: 1.3, value: 0.5)
        await mic.decodes.wait(atLeast: 1, "the first decode")
        let before = mic.decodes.value

        feed(seconds: 0.6, value: 0.5)
        feed(seconds: 1.2, value: 0)
        await mic.decodes.wait(atLeast: before + 1, "the tail to decode")
        await session.stop()
    }

    @Test("a tap consent nobody answers still lets Stop end the session")
    func unansweredConsentStopsOnStop() async throws {
        let probe = UninterruptibleGate()
        let fake = SessionFakeTap(probeGate: probe)
        let cache = StreamingModelCache.probing(CacheProbe())
        let source = CaptionSource.app(bundleID: "us.zoom.xos")
        let session = try Self.session(
            source: source, capture: { CaptionCapture.external($0, environment: fake.environment) }, cache: cache
        )
        let starting = GuardedTask { try await session.start(options: TranscriptionOptions(model: Self.tiny)) }
        await probe.arrivals.wait(atLeast: 1, "the consent probe to be waiting")

        let stopping = GuardedTask { await session.stop() }
        _ = try await stopping.value("the stop to return while the dialog is up")
        let events = try #require(try await starting.value("the start to return"))
        for await _ in events {}
        #expect(fake.sourcesMade == 0)
        probe.open()
    }

    @Test("an undetermined tap goes through the probe and then captures")
    func undeterminedProbesThenStarts() async throws {
        let fake = SessionFakeTap(tap: .undetermined, tapAfterProbe: .granted)
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(
            source: .app(bundleID: "us.zoom.xos"),
            capture: { CaptionCapture.external($0, environment: fake.environment) }, cache: cache
        )
        let events = try #require(try await GuardedTask {
            try await session.start(options: TranscriptionOptions(model: Self.tiny))
        }.value("the start to return"))
        #expect(fake.probes == 1)
        #expect(fake.sourcesMade == 1)
        await session.stop()
        for await _ in events {}
    }

    @Test("a denied tap fails the session with the app text before any capture exists")
    func deniedTapFailsFast() async throws {
        let fake = SessionFakeTap(tap: .denied)
        let cache = StreamingModelCache.probing(CacheProbe())
        let session = try Self.session(
            source: .app(bundleID: "us.zoom.xos"),
            capture: { CaptionCapture.external($0, environment: fake.environment) }, cache: cache
        )
        await #expect(throws: StreamingCaptureFailed(text: FixedFailureText.appAudioNotAllowed)) {
            _ = try await GuardedTask {
                try await session.start(options: TranscriptionOptions(model: Self.tiny))
            }.value("the start to return")
        }
        #expect(fake.sourcesMade == 0)
        #expect(fake.probes == 0)
    }
    #endif
}

#if os(macOS)
private final class SessionFakeTap: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (probes: 0, sources: 0))
    private let tap: SystemAudioRecordingPermission
    private let tapAfterProbe: SystemAudioRecordingPermission
    private let probeGate: UninterruptibleGate?

    init(
        tap: SystemAudioRecordingPermission = .undetermined, tapAfterProbe: SystemAudioRecordingPermission = .granted,
        probeGate: UninterruptibleGate? = nil
    ) {
        self.tap = tap
        self.tapAfterProbe = tapAfterProbe
        self.probeGate = probeGate
    }

    var probes: Int { state.withLock { $0.probes } }
    var sourcesMade: Int { state.withLock { $0.sources } }

    var environment: CaptionCaptureEnvironment {
        CaptionCaptureEnvironment(
            permissions: CapturePermissionCheck(
                screenRecordingGranted: { true },
                tapStatus: { [self] in state.withLock { $0.probes > 0 } ? tapAfterProbe : tap },
                probeTapConsent: { [self] in
                    state.withLock { $0.probes += 1 }
                    await probeGate?.wait()
                }
            ),
            fixtureURL: { nil },
            processObjects: { _ in [1] },
            makeSystemSource: { [self] _ in made() },
            makeTapSource: { [self] _, _ in made() },
            startTimeout: .seconds(15),
            clock: ContinuousClock()
        )
    }

    private func made() -> IdleSource {
        state.withLock { $0.sources += 1 }
        return IdleSource()
    }
}

private actor IdleSource: LiveAudioSource, TargetsGoneReporting {
    func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async {}
    func start() async throws {}
    func prepare() async throws -> URL { throw CancellationError() }
    func cancel() async {}
}
#endif

#if os(macOS)
/// A source whose callback the test calls, standing in for a tap that delivers small buffers.
private actor PushableSource: LiveAudioSource, TargetsGoneReporting {
    func whenTargetsGone(_ handler: @escaping @Sendable () -> Void) async {}

    private final class Box: Sendable {
        let sink = OSAllocatedUnfairLock<(@Sendable ([Float]) -> Void)?>(initialState: nil)
    }

    private nonisolated let box = Box()

    nonisolated func push(_ samples: [Float]) { box.sink.withLock { $0 }?(samples) }

    nonisolated var environment: CaptionCaptureEnvironment {
        CaptionCaptureEnvironment(
            permissions: CapturePermissionCheck(
                screenRecordingGranted: { true }, tapStatus: { .granted }, probeTapConsent: {}
            ),
            fixtureURL: { nil },
            processObjects: { _ in [1] },
            makeSystemSource: { [self] sink in
                box.sink.withLock { $0 = sink }
                return self
            },
            makeTapSource: { [self] _, sink in
                box.sink.withLock { $0 = sink }
                return self
            },
            startTimeout: .seconds(15),
            clock: ContinuousClock()
        )
    }

    func start() async throws {}
    func prepare() async throws -> URL { throw CancellationError() }
    func cancel() async {}
}
#endif

private final class EndHandlerBox: Sendable {
    private let handler = OSAllocatedUnfairLock<(@Sendable (any Error) -> Void)?>(initialState: nil)
    func register(_ new: @escaping @Sendable (any Error) -> Void) { handler.withLock { $0 = new } }
    func end() { handler.withLock { $0 }?(CaptionCaptureError(text: FixedFailureText.systemAudioStopped)) }
}

@Suite("Capture end event order")
struct CaptureEndEventOrderTests {
    @Test("a line confirmed by the decode in flight at the end reaches the stream before .failed", .timeLimit(.minutes(1)), arguments: 0..<20)
    func confirmedBeforeFailed(_ round: Int) async throws {
        let session = StreamingTranscriptionSession()
        let harness = TakeHarness()
        let signal = EndHandlerBox()
        let gate = UninterruptibleGate()
        var configuration = StreamingRealtimeLoop.Configuration()
        configuration.useVAD = false
        let loopConfiguration = configuration
        let events = await session.launch(options: TranscriptionOptions(), speakerLabeler: nil, persister: nil) { sink, confirmed in
            StreamingRealtimeLoop(
                configuration: loopConfiguration,
                decodingOptions: DecodingOptions(),
                dependencies: .init(
                    requestPermission: { true },
                    startCapture: { ingest in harness.install { _ = ingest($0) } },
                    stopCapture: {},
                    whenCaptureEnds: { signal.register($0) },
                    transcribe: { samples, _, _ in
                        await gate.wait()
                        harness.recordDecode(sampleCount: samples.count)
                        return TranscriptionResult(
                            text: "", segments: [
                                TranscriptionSegment(start: 0, end: 1, text: " one"),
                                TranscriptionSegment(start: 1, end: 2, text: " two"),
                                TranscriptionSegment(start: 2, end: 3, text: " three"),
                            ], language: "en", timings: TranscriptionTimings()
                        )
                    },
                    tick: { try await Task.sleep(nanoseconds: 1_000_000) }
                ),
                onPartial: { sink.handlePartial(text: $0) },
                onEnergy: { sink.handleEnergy(last: $0) },
                onConfirmed: { confirmed.yield($0) }
            )
        }
        await harness.captureStarted.wait("capture to start")
        harness.push([Float](repeating: 0.5, count: 32_000))
        await gate.arrivals.wait(atLeast: 1, "the decode to park")
        signal.end()
        try await Task.sleep(for: .milliseconds(20))
        gate.open()
        var order: [String] = []
        for await event in events {
            switch event {
            case .confirmed(let segment): order.append("confirmed:\(segment.text)")
            case .failed: order.append("failed")
            default: break
            }
        }
        #expect(order == ["confirmed:one", "confirmed:two", "confirmed:three", "failed"], "round \(round): \(order)")
    }
}
