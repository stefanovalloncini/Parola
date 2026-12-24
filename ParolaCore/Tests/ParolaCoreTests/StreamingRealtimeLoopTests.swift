import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private let sampleRate = 16_000

private final class FakeCapture: Sendable {
    // A named struct, not a tuple: a tuple element is lowered at the lock's opaque abstraction, so every `withLock` adds a reabstraction-thunk pair to the callback.
    private struct State {
        var callback: (@Sendable ([Float]) -> Bool)?
        var starts = 0
        var stops = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ callback: @escaping @Sendable ([Float]) -> Bool) {
        state.withLock {
            $0.callback = callback
            $0.starts += 1
        }
    }

    func markStopped() {
        state.withLock { $0.stops += 1 }
    }

    var installed: Bool { state.withLock { $0.callback != nil } }
    var stopped: Bool { state.withLock { $0.stops > 0 } }
    var stopCount: Int { state.withLock { $0.stops } }
    var startCount: Int { state.withLock { $0.starts } }

    func push(_ samples: [Float]) {
        let callback = state.withLock { $0.callback }
        _ = callback?(samples)
    }

    func push(seconds: Double, value: Float) {
        push([Float](repeating: value, count: Int(seconds * Double(sampleRate))))
    }

    func pushRamp(seconds: Double) {
        let count = Int(seconds * Double(sampleRate))
        push((0..<count).map { Float($0) / Float(count) })
    }

    func pushBuffers(count: Int, secondsEach: Double, value: Float) {
        let samplesEach = Int(secondsEach * Double(sampleRate))
        for _ in 0..<count {
            push([Float](repeating: value, count: samplesEach))
        }
    }
}

private actor TranscribeScript {
    struct Call {
        var sampleCount: Int
        var clip: [Float]
        var firstSample: Float
        var windowClipTime: Float
    }

    private var queued: [[TranscriptionSegment]]
    private let failure: (any Error)?
    private(set) var calls: [Call] = []

    init(responses: [[TranscriptionSegment]], failure: (any Error)? = nil) {
        self.queued = responses
        self.failure = failure
    }

    func invoke(_ samples: [Float], _ options: DecodingOptions) throws -> TranscriptionResult {
        calls.append(Call(
            sampleCount: samples.count,
            clip: options.clipTimestamps,
            firstSample: samples.first ?? .nan,
            windowClipTime: options.windowClipTime
        ))
        if let failure { throw failure }
        let segments = queued.isEmpty ? [] : queued.removeFirst()
        return TranscriptionResult(text: "", segments: segments, language: "en", timings: TranscriptionTimings())
    }

    var callCount: Int { calls.count }
}

private final class EventRecorder: Sendable {
    private let state = OSAllocatedUnfairLock<(partials: [String], batches: [ConfirmedAudioBatch])>(
        initialState: ([], [])
    )

    func recordPartial(_ text: String) {
        state.withLock { $0.partials.append(text) }
    }

    func recordBatch(_ batch: ConfirmedAudioBatch) {
        state.withLock { $0.batches.append(batch) }
    }

    var partials: [String] { state.withLock { $0.partials } }
    var batches: [ConfirmedAudioBatch] { state.withLock { $0.batches } }
}

private final class SlowDecoder: Sendable {
    private struct State {
        var stepsPerCall: [Int] = []
        var sampleCounts: [Int] = []
    }

    static let fullSteps = 100
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let responses: [[TranscriptionSegment]]
    let parked = TestSignal()
    let released = TestSignal()
    private let failsWhenInterrupted: Bool

    init(responses: [[TranscriptionSegment]], failsWhenInterrupted: Bool = false) {
        self.responses = responses
        self.failsWhenInterrupted = failsWhenInterrupted
    }

    var stepsPerCall: [Int] { state.withLock { $0.stepsPerCall } }
    var sampleCounts: [Int] { state.withLock { $0.sampleCounts } }

    /// The first call parks after its first step until `released` fires; later calls run to the end unless the loop stops them.
    func decode(_ samples: [Float], _ callback: TranscriptionCallback) async throws -> TranscriptionResult {
        let index = state.withLock { state -> Int in
            state.sampleCounts.append(samples.count)
            return state.sampleCounts.count - 1
        }
        var steps = 0
        for _ in 0..<Self.fullSteps {
            await Task.yield()
            steps += 1
            let progress = TranscriptionProgress(timings: TranscriptionTimings(), text: "", tokens: [])
            if callback(progress) == false {
                if failsWhenInterrupted, index == 0 { throw ScriptError() }
                break
            }
            if index == 0, steps == 1 {
                parked.fire()
                await released.wait("the test to release the first decode")
            }
        }
        let finished = steps
        state.withLock { $0.stepsPerCall.append(finished) }
        let segments = index < responses.count ? responses[index] : []
        return TranscriptionResult(text: "", segments: segments, language: "en", timings: TranscriptionTimings())
    }
}

private func makeSlowLoop(
    decoder: SlowDecoder, useVAD: Bool
) -> (loop: StreamingRealtimeLoop, capture: FakeCapture, recorder: EventRecorder) {
    let capture = FakeCapture()
    let recorder = EventRecorder()
    var config = StreamingRealtimeLoop.Configuration()
    config.useVAD = useVAD
    let loop = StreamingRealtimeLoop(
        configuration: config,
        decodingOptions: DecodingOptions(),
        dependencies: .init(
            requestPermission: { true },
            startCapture: { capture.install($0) },
            stopCapture: { capture.markStopped() },
            transcribe: { samples, _, callback in try await decoder.decode(samples, callback) },
            tick: { try await Task.sleep(nanoseconds: 1_000_000) }
        ),
        onPartial: { recorder.recordPartial($0) },
        onEnergy: { _ in },
        onConfirmed: { recorder.recordBatch($0) }
    )
    return (loop, capture, recorder)
}

private struct ScriptError: Error {}

/// A first-run microphone prompt that stays up until the test answers it.
private actor PermissionPrompt {
    private var waiter: CheckedContinuation<Bool, Never>?
    private(set) var isShowing = false

    func ask() async -> Bool {
        isShowing = true
        return await withCheckedContinuation { waiter = $0 }
    }

    func answer(_ granted: Bool) {
        waiter?.resume(returning: granted)
        waiter = nil
    }
}

private func segment(_ start: Float, _ end: Float, _ text: String) -> TranscriptionSegment {
    TranscriptionSegment(start: start, end: end, text: text)
}

private func eventually(
    timeoutMs: Int = 120_000,
    _ condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
    while !Task.isCancelled, ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return await condition()
}

/// The test's hold on `loop.run()`: letting go of it cancels the run, so a test that ends early leaves no loop ticking.
private final class LoopRun: Sendable {
    private let run: GuardedTask<StreamingRealtimeLoop.Outcome>

    init(_ loop: StreamingRealtimeLoop) {
        run = GuardedTask { await loop.run() }
    }

    deinit { run.cancel() }

    func cancel() { run.cancel() }

    /// nil when the run never ends: the wait records an issue and cancels it instead of parking the suite.
    func outcome(sourceLocation: SourceLocation = #_sourceLocation) async -> StreamingRealtimeLoop.Outcome? {
        try? await run.value("the loop's run to end", sourceLocation: sourceLocation)
    }
}

private func makeLoop(
    responses: [[TranscriptionSegment]],
    failure: (any Error)? = nil,
    startFailure: (any Error)? = nil,
    useVAD: Bool = false,
    wantsConfirmedAudio: Bool = false,
    maxWindowSeconds: Double = 60,
    permissionGranted: Bool = true,
    requestPermission: (@Sendable () async -> Bool)? = nil,
    confirming: StreamingRealtimeLoop.Confirming? = nil
) -> (loop: StreamingRealtimeLoop, capture: FakeCapture, script: TranscribeScript, recorder: EventRecorder) {
    let capture = FakeCapture()
    let script = TranscribeScript(responses: responses, failure: failure)
    let recorder = EventRecorder()
    var config = StreamingRealtimeLoop.Configuration()
    config.useVAD = useVAD
    config.wantsConfirmedAudio = wantsConfirmedAudio
    config.maxWindowSeconds = maxWindowSeconds
    let transcribe: StreamingRealtimeLoop.Transcribe = { samples, options, _ in try await script.invoke(samples, options) }
    let model: StreamingRealtimeLoop.Dependencies.Model = confirming.map { check in
        .loading { StreamingRealtimeLoop.Decoder(options: DecodingOptions(), transcribe: transcribe, confirming: check) }
    } ?? .ready(transcribe)
    let loop = StreamingRealtimeLoop(
        configuration: config,
        decodingOptions: DecodingOptions(),
        dependencies: .init(
            requestPermission: requestPermission ?? { permissionGranted },
            startCapture: { callback in
                if let startFailure { throw startFailure }
                capture.install(callback)
            },
            stopCapture: { capture.markStopped() },
            model: model,
            tick: { try await Task.sleep(nanoseconds: 1_000_000) }
        ),
        onPartial: { recorder.recordPartial($0) },
        onEnergy: { _ in },
        onConfirmed: { recorder.recordBatch($0) }
    )
    return (loop, capture, script, recorder)
}

@Suite("Streaming realtime loop")
struct StreamingRealtimeLoopTests {
    @Test("each captured buffer writes the level meter, with no hop through the session")
    func captureWritesTheLevelMeter() async throws {
        let capture = FakeCapture()
        let meter = LevelMeter()
        let loop = StreamingRealtimeLoop(
            configuration: .init(),
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                transcribe: { _, _, _ in TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings()) },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            levelMeter: meter,
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 0.1, value: 0.1)
        #expect(abs(meter.level - AudioLevel.normalised(rms: 0.1)) < 0.001)
        capture.push(seconds: 0.1, value: 0)
        #expect(meter.level == 0)
        #expect(meter.takePeak() > 0.6)

        await loop.stop()
        _ = await runTask.outcome()
    }

    // WhisperKit reports progress from low-priority tasks of its own, so on a busy Mac the last report comes after the result.
    @Test("progress reported after its decode has ended is dropped, or a dictation would type its words twice")
    func lateProgressIsDropped() async throws {
        let capture = FakeCapture()
        let recorder = EventRecorder()
        let late = OSAllocatedUnfairLock<[@Sendable (TranscriptionProgress) -> Bool?]>(initialState: [])
        var config = StreamingRealtimeLoop.Configuration()
        config.useVAD = false
        let loop = StreamingRealtimeLoop(
            configuration: config,
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                transcribe: { _, _, callback in
                    _ = callback(TranscriptionProgress(timings: TranscriptionTimings(), text: "See you", tokens: []))
                    late.withLock { $0.append(callback) }
                    return TranscriptionResult(text: "", segments: [segment(0, 2, "See you at seven.")], language: "en", timings: TranscriptionTimings())
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { recorder.recordPartial($0) },
            onEnergy: { _ in },
            onConfirmed: { recorder.recordBatch($0) }
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)
        capture.push(seconds: 2, value: 0.5)
        let decoded = await eventually { recorder.partials.contains("See you") }
        #expect(decoded)

        await loop.stop()
        _ = await runTask.outcome()
        #expect(recorder.batches.flatMap { $0.segments.map(\.text) } == ["See you at seven."])
        for report in late.withLock({ $0 }) { _ = report(TranscriptionProgress(timings: TranscriptionTimings(), text: "late words", tokens: [])) }

        #expect(!recorder.partials.contains("late words"))
    }

    @Test("restarting the capture stops it and starts it again once, and the audio after it reaches the same window")
    func restartBringsTheCaptureBackIntoTheSameRun() async throws {
        let (loop, capture, script, _) = makeLoop(responses: [])
        try await loop.restartCapture()
        #expect(capture.startCount == 0 && capture.stopCount == 0, "a loop that has not started has nothing to restart")

        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)
        capture.push(seconds: 2, value: 0.5)
        let firstDecode = await eventually { await script.callCount == 1 }
        #expect(firstDecode)

        try await loop.restartCapture()
        #expect(capture.stopCount == 1)
        #expect(capture.startCount == 2)

        capture.push(seconds: 2, value: 0.5)
        let secondDecode = await eventually { await script.callCount == 2 }
        #expect(secondDecode)
        let call = try #require(await script.calls.last)
        #expect(call.sampleCount == 4 * sampleRate, "the window kept what came before the restart")

        await loop.stop()
        _ = await runTask.outcome()
        let stops = capture.stopCount
        try await loop.restartCapture()
        #expect(capture.startCount == 2 && capture.stopCount == stops, "a stopped loop is not brought back")
    }

    @Test("polling the capture leaves its callback one frame deep")
    func pollingDoesNotNestTheCallback() {
        let capture = FakeCapture()
        let depths = OSAllocatedUnfairLock<[Int]>(initialState: [])
        capture.install { _ in
            depths.withLock { $0.append(Thread.callStackSymbols.count) }
            return true
        }
        capture.push([])
        for _ in 0..<200 { _ = capture.installed }
        capture.push([])
        let measured = depths.withLock { $0 }
        #expect(measured.count == 2)
        #expect(measured.first == measured.last)
    }

    @Test("confirmed timestamps stay absolute across a purge boundary")
    func timestampsAbsoluteAcrossPurge() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 4, "a"), segment(4, 8, "b"), segment(8, 9, "c")],
            [segment(2, 6, "d"), segment(6, 10, "e"), segment(10, 12, "f")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let scriptCalledOnce = await eventually { await script.callCount == 1 }
        #expect(scriptCalledOnce)
        let call1 = try #require(await script.calls.first)
        #expect(call1.sampleCount == 10 * sampleRate)
        #expect(call1.clip == [0])

        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        let batch1 = try #require(recorder.batches.first)
        #expect(batch1.segments.map(\.text) == ["a"])
        #expect(batch1.segments.map(\.start) == [0])
        #expect(batch1.segments.map(\.end) == [4])

        let windowOffsetAt2Seconds = await eventually { await loop.windowStartOffsetSamples() == 2 * sampleRate }
        #expect(windowOffsetAt2Seconds)
        #expect(await loop.windowSampleCount() == 8 * sampleRate)

        capture.push(seconds: 6, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let call2 = try #require(await script.calls.last)
        #expect(call2.sampleCount == 14 * sampleRate)
        #expect(call2.clip == [2])
        #expect(call2.firstSample == Float(2 * sampleRate) / Float(10 * sampleRate))

        let twoBatchesRecorded = await eventually { recorder.batches.count == 2 }
        #expect(twoBatchesRecorded)
        let batch2 = try #require(recorder.batches.last)
        #expect(batch2.segments.map(\.text) == ["d"])
        #expect(batch2.segments.map(\.start) == [4])
        #expect(batch2.segments.map(\.end) == [8])

        let windowOffsetAt6Seconds = await eventually { await loop.windowStartOffsetSamples() == 6 * sampleRate }
        #expect(windowOffsetAt6Seconds)
        #expect(await loop.windowSampleCount() == 10 * sampleRate)

        #expect(recorder.partials.contains("b c"))
        #expect(recorder.partials.contains("e f"))

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("confirmed batches carry the audio slice for the confirmed span")
    func confirmedBatchesCarryAudio() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [
                [segment(0, 4, "a"), segment(4, 8, "b"), segment(8, 9, "c")],
                [segment(2, 6, "d"), segment(6, 10, "e"), segment(10, 12, "f")],
            ],
            wantsConfirmedAudio: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        let batch1 = try #require(recorder.batches.first)
        #expect(batch1.windowStartSeconds == 0)
        #expect(batch1.audioWindow.count == Int(4.5 * Double(sampleRate)))

        capture.push(seconds: 6, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let twoBatchesRecorded = await eventually { recorder.batches.count == 2 }
        #expect(twoBatchesRecorded)
        let batch2 = try #require(recorder.batches.last)
        #expect(batch2.windowStartSeconds == 3.5)
        #expect(batch2.audioWindow.count == 5 * sampleRate)
        #expect(batch2.audioWindow.first == Float(Int(3.5 * Double(sampleRate))) / Float(10 * sampleRate))

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("lines a check rewrites before they confirm print in its place, and the next decode starts where the decoded ones ended")
    func checkedLinesPrintInPlace() async throws {
        let checks = OSAllocatedUnfairLock(initialState: [StreamingRealtimeLoop.ConfirmContext]())
        let (loop, capture, script, recorder) = makeLoop(
            responses: [
                [segment(0, 4, "a"), segment(4, 8, "b"), segment(8, 9, "c")],
                [segment(4, 6, "d"), segment(6, 10, "e"), segment(10, 12, "f")],
            ],
            confirming: { lines, context in
                checks.withLock { $0.append(context) }
                return lines.map { line in
                    var heard = line
                    heard.text = line.text.uppercased()
                    heard.end = line.end - 0.5
                    return heard
                }
            }
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        #expect(recorder.batches.first?.segments.map(\.text) == ["A"])
        let first = try #require(checks.withLock { $0.first })
        #expect(first.language == "en" && first.windowStart == 0 && first.before == 0 && first.after == 4)
        #expect(first.window.count == 10 * sampleRate)

        capture.push(seconds: 6, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        #expect(await script.calls.last?.clip == [2])
        let twoBatchesRecorded = await eventually { recorder.batches.count == 2 }
        #expect(twoBatchesRecorded)
        #expect(recorder.batches.last?.segments.map(\.text) == ["D"])

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("a regressive segment at the end of the prefix keeps the rest confirmable")
    func regressiveSegmentKeepsPrefix() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 4, "a"), segment(4, 8, "b"), segment(8, 9, "c")],
            [
                segment(2, 6, "d"), segment(6, 10, "e"), segment(1, 1.5, "oops"),
                segment(10, 12, "f"), segment(12, 14, "g"),
            ],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 10, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        #expect(recorder.batches.first?.segments.map(\.text) == ["a"])

        capture.push(seconds: 6, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let twoBatchesRecorded = await eventually { recorder.batches.count == 2 }
        #expect(twoBatchesRecorded)
        let batch = try #require(recorder.batches.last)
        #expect(batch.segments.map(\.text) == ["d", "e"], "the segment behind the watermark is the only one dropped")
        #expect(batch.segments.map(\.end) == [8, 12])

        let windowOffsetAt10Seconds = await eventually { await loop.windowStartOffsetSamples() == 10 * sampleRate }
        #expect(windowOffsetAt10Seconds)

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("a confirmed end past the retained tail keeps the tail's audio")
    func overshootingEndKeepsRetainedAudio() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [
                [segment(0, 9, "a"), segment(4, 6, "b"), segment(6, 8, "c")],
                [segment(2, 4, "b"), segment(4, 6, "c")],
            ],
            wantsConfirmedAudio: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        #expect(recorder.batches.first?.segments.map(\.text) == ["a"])
        let windowOffsetAt2SecondsAfterRamp = await eventually { await loop.windowStartOffsetSamples() == 2 * sampleRate }
        #expect(windowOffsetAt2SecondsAfterRamp)

        capture.push(seconds: 2, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)

        await loop.stop()
        _ = await runTask.outcome()

        #expect(recorder.batches.count == 2)
        let tail = try #require(recorder.batches.last)
        #expect(tail.segments.map(\.text) == ["b", "c"])
        #expect(tail.windowStartSeconds == 3.5)
        #expect(tail.audioWindow.count == 5 * sampleRate)
    }

    // Whisper pads short windows to 30 s and dates its hallucinations from the padding: a 1.1 s
    // window really does come back as one "[BLANK_AUDIO]" segment ending at 10 s.
    @Test("a hallucinated end past the decoded audio does not skip the speech that follows")
    func hallucinatedEndDoesNotSkipLaterSpeech() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 28, "[BLANK_AUDIO]"), segment(28, 29, "uh"), segment(29, 30, "uh")],
            [
                segment(2, 4, "the quick"), segment(4, 5, "brown fox"),
                segment(5, 6, "lazy dog"), segment(6, 7, "tail"),
            ],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 5, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        let windowOffsetAt3Seconds = await eventually { await loop.windowStartOffsetSamples() == 3 * sampleRate }
        #expect(
            windowOffsetAt3Seconds,
            "the watermark stops at the 5 s actually decoded, so the purge keeps the speech"
        )

        capture.push(seconds: 5, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let call2 = try #require(await script.calls.last)
        #expect(call2.sampleCount == 7 * sampleRate)
        #expect(call2.clip == [2], "the decode starts inside the window, not past everything it holds")

        await loop.stop()
        _ = await runTask.outcome()

        #expect(
            recorder.batches.flatMap { $0.segments.map(\.text) }
                == ["[BLANK_AUDIO]", "the quick", "brown fox", "lazy dog", "tail"],
            "the speech after the hallucination still reaches the transcript"
        )
    }

    @Test("the next decode clips behind a retained segment, not past it")
    func clipStaysBehindTheRetainedTail() async throws {
        let (loop, capture, script, _) = makeLoop(responses: [
            [segment(0, 9, "a"), segment(3, 5, "b"), segment(5, 7, "c")],
            [segment(2, 4, "b"), segment(4, 6, "c"), segment(6, 8, "d")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 10, value: 0.5)
        let windowOffsetAt1Second = await eventually { await loop.windowStartOffsetSamples() == 1 * sampleRate }
        #expect(windowOffsetAt1Second)

        capture.push(seconds: 2, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let call2 = try #require(await script.calls.last)
        #expect(call2.sampleCount == 11 * sampleRate)
        #expect(call2.clip == [2], "3 s in, where the retained segment starts")

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("a re-emitted segment is confirmed only once")
    func reEmittedSegmentIsConfirmedOnce() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 3, "one"), segment(3, 4, "two"), segment(4, 8, "three"), segment(8, 9, "four")],
            [segment(1, 2, "two"), segment(2, 6, "three"), segment(6, 7, "four"), segment(7, 9, "five")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 10, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        let windowOffsetAt2Seconds = await eventually { await loop.windowStartOffsetSamples() == 2 * sampleRate }
        #expect(windowOffsetAt2Seconds)

        capture.push(seconds: 4, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let twoBatchesRecorded = await eventually { recorder.batches.count == 2 }
        #expect(twoBatchesRecorded)

        await loop.stop()
        _ = await runTask.outcome()

        #expect(
            recorder.batches.flatMap { $0.segments.map(\.text) } == ["one", "two", "three", "four", "five"],
            "the re-decoded segment ending at the watermark is not delivered twice"
        )
    }

    @Test("an out-of-order confirmed batch still carries its audio")
    func outOfOrderBatchCarriesAudio() async throws {
        let (loop, capture, _, recorder) = makeLoop(
            responses: [[
                segment(8, 9, "late"), segment(0, 1, "early"),
                segment(9, 10, "x"), segment(10, 11, "y"),
            ]],
            wantsConfirmedAudio: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)
        let batch = try #require(recorder.batches.first)
        #expect(batch.segments.map(\.text) == ["late", "early"])
        #expect(batch.windowStartSeconds == 0)
        #expect(batch.audioWindow.count == Int(9.5 * Double(sampleRate)))

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("a capture that fails to start is stopped exactly once")
    func startCaptureFailureStopsCapture() async throws {
        let (loop, capture, _, _) = makeLoop(responses: [], startFailure: ScriptError())
        let outcome = await loop.run()
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopCount == 1)
        await loop.stop()
        #expect(capture.stopCount == 1)
    }

    @Test("VAD holds transcription until voice appears")
    func vadGatesTranscription() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [[segment(3, 4, "hi")]],
            useVAD: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 30, secondsEach: 0.1, value: 0)
        let waiting = await eventually { recorder.partials.contains("Waiting for speech...") }
        #expect(await script.callCount == 0)
        #expect(waiting)

        capture.pushBuffers(count: 20, secondsEach: 0.1, value: 0.5)
        let scriptCalledAtLeastOnce = await eventually { await script.callCount >= 1 }
        #expect(scriptCalledAtLeastOnce)

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("sustained silence caps the retained window")
    func silenceCapsWindow() async throws {
        let (loop, capture, script, _) = makeLoop(responses: [], useVAD: true)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 70, secondsEach: 1, value: 0)
        let windowOffsetAt10SecondsLate = await eventually { await loop.windowStartOffsetSamples() == 10 * sampleRate }
        #expect(windowOffsetAt10SecondsLate)
        #expect(await loop.windowSampleCount() == 60 * sampleRate)

        capture.pushBuffers(count: 10, secondsEach: 1, value: 0)
        let windowOffsetAt20Seconds = await eventually { await loop.windowStartOffsetSamples() == 20 * sampleRate }
        #expect(windowOffsetAt20Seconds)
        #expect(await loop.windowSampleCount() == 60 * sampleRate)
        #expect(await script.callCount == 0)

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("the cap bounds the decode when segments never confirm")
    func capBoundsDecodeWithoutConfirmations() async throws {
        let (loop, capture, script, _) = makeLoop(responses: [[], []], maxWindowSeconds: 4)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 3, value: 0.5)
        let scriptCalledOnce = await eventually { await script.callCount == 1 }
        #expect(scriptCalledOnce)
        let call1 = try #require(await script.calls.first)
        #expect(call1.sampleCount == 3 * sampleRate)

        capture.push(seconds: 3, value: 0.5)
        let scriptCalledTwice = await eventually { await script.callCount == 2 }
        #expect(scriptCalledTwice)
        let call2 = try #require(await script.calls.last)
        #expect(call2.sampleCount == 4 * sampleRate)
        #expect(await loop.windowStartOffsetSamples() == 2 * sampleRate)

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("stop promotes the unconfirmed tail and freezes further input")
    func stopEndsLoop() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 4, "a"), segment(4, 8, "b"), segment(8, 9, "c")],
            [segment(2, 6, "d"), segment(6, 10, "e"), segment(10, 12, "f")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushRamp(seconds: 10)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        await loop.stop()
        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopped)
        #expect(recorder.batches.count == 2, "the unconfirmed tail is promoted at stop")
        #expect(recorder.batches.last?.segments.map(\.text) == ["b", "c"])

        capture.push(seconds: 6, value: 0.5)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(await script.callCount == 1)
        #expect(recorder.batches.count == 2)
    }

    @Test("stop decodes audio that arrived after the last iteration")
    func stopFlushesTrailingAudio() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")],
            [segment(1, 2, "b"), segment(2, 3, "c"), segment(3, 3.5, "tail")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 3, value: 0.5)
        let scriptCalledOnce = await eventually { await script.callCount == 1 }
        #expect(scriptCalledOnce)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.push(seconds: 0.5, value: 0.5)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(await script.callCount == 2, "the sub-second tail is decoded at stop")
        let flushCall = try #require(await script.calls.last)
        #expect(flushCall.sampleCount == Int(3.5 * Double(sampleRate)))
        #expect(recorder.batches.count == 2)
        #expect(recorder.batches.last?.segments.map(\.text) == ["b", "c", "tail"], "the flush confirms everything it decodes")
    }

    @Test("stop interrupts the in-flight decode so the final flush is the only full decode")
    func stopInterruptsInFlightDecode() async throws {
        let decoder = SlowDecoder(responses: [
            [segment(0, 1, "stale")],
            [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")],
        ])
        let (loop, capture, recorder) = makeSlowLoop(decoder: decoder, useVAD: false)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 3, value: 0.5)
        await decoder.parked.wait("the first decode to park")
        capture.push(seconds: 0.5, value: 0.5)
        await loop.stop()
        decoder.released.fire()
        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }

        #expect(decoder.stepsPerCall == [2, SlowDecoder.fullSteps], "the in-flight decode ends at its next progress callback")
        #expect(decoder.sampleCounts == [3 * sampleRate, Int(3.5 * Double(sampleRate))])
        #expect(recorder.batches.flatMap(\.segments).map(\.text) == ["a", "b", "c"], "the interrupted result is dropped")
    }

    @Test("an error from the decode a stop cut short still lets the flush run")
    func interruptedDecodeErrorFallsThroughToTheFlush() async throws {
        let decoder = SlowDecoder(
            responses: [[], [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")]],
            failsWhenInterrupted: true
        )
        let (loop, capture, recorder) = makeSlowLoop(decoder: decoder, useVAD: false)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 3, value: 0.5)
        await decoder.parked.wait("the first decode to park")
        capture.push(seconds: 0.5, value: 0.5)
        await loop.stop()
        decoder.released.fire()
        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(recorder.batches.flatMap(\.segments).map(\.text) == ["a", "b", "c"])
    }

    @Test("a stop with a silent tail lets the in-flight decode finish and promotes it, with no second decode")
    func silentTailAtStopLetsTheDecodeFinish() async throws {
        let decoder = SlowDecoder(responses: [[segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")]])
        let (loop, capture, recorder) = makeSlowLoop(decoder: decoder, useVAD: true)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        await decoder.parked.wait("the first decode to park")
        capture.pushBuffers(count: 20, secondsEach: 0.1, value: 0)
        await loop.stop()
        decoder.released.fire()
        _ = await runTask.outcome()

        #expect(decoder.stepsPerCall == [SlowDecoder.fullSteps])
        #expect(decoder.sampleCounts == [Int(3.1 * Double(sampleRate))])
        #expect(recorder.batches.flatMap(\.segments).map(\.text) == ["a", "b", "c"])
    }

    @Test("a stop with speech after the cut decode re-decodes the whole window")
    func interruptedFlushWithVoicedTailDecodesEverything() async throws {
        let decoder = SlowDecoder(responses: [[segment(0, 1, "stale")], [segment(0, 4, "a")]])
        let (loop, capture, _) = makeSlowLoop(decoder: decoder, useVAD: true)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        await decoder.parked.wait("the first decode to park")
        capture.pushBuffers(count: 10, secondsEach: 0.1, value: 0.5)
        await loop.stop()
        decoder.released.fire()
        _ = await runTask.outcome()

        #expect(decoder.stepsPerCall.first == 2)
        #expect(decoder.sampleCounts == [Int(3.1 * Double(sampleRate)), Int(4.1 * Double(sampleRate))])
    }

    @Test("stop after a silent tail skips the flush decode but keeps the last hypothesis")
    func stopSkipsFlushForSilence() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [[segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")]],
            useVAD: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        // The voice arrives as one buffer: split across many, an iteration landing mid-push
        // would leave undecoded speech in the tail and the flush would rightly decode it.
        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        let scriptCalledOnce = await eventually { await script.callCount == 1 }
        #expect(scriptCalledOnce)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.pushBuffers(count: 20, secondsEach: 0.1, value: 0)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(await script.callCount == 1, "a silence-only tail is not decoded")
        #expect(recorder.batches.count == 2)
        #expect(recorder.batches.last?.segments.map(\.text) == ["b", "c"])
    }

    /// cs-it-en's live take: the last window came out in Korean over the silent tail, and the stop paid a detect and a
    /// decode to check lines it then threw away.
    @Test("at the stop, held lines over the silent tail go without the check, a voiced one is still checked", arguments: [false, true])
    func stopSkipsTheCheckOverSilence(_ voicedLineHeld: Bool) async throws {
        let checks = OSAllocatedUnfairLock(initialState: [[String]]())
        let decoded = voicedLineHeld
            ? [segment(0, 1, "a"), segment(1, 3, "b"), segment(3.3, 5, "MBC 뉴스 김성현입니다.")]
            : [segment(0, 1, "a"), segment(1, 3, "b"), segment(3.3, 4, "MBC 뉴스"), segment(4, 5, "김성현입니다.")]
        let (loop, capture, script, recorder) = makeLoop(responses: [decoded], useVAD: true, confirming: { lines, _ in
            checks.withLock { $0.append(lines.map(\.text)) }
            return lines
        })
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.pushBuffers(count: 20, secondsEach: 0.1, value: 0)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(await script.callCount == 1)
        if voicedLineHeld {
            #expect(checks.withLock { $0 } == [["a"], ["b"]])
            #expect(recorder.batches.map { $0.segments.map(\.text) } == [["a"], ["b"]])
        } else {
            #expect(checks.withLock { $0 } == [["a", "b"]])
            #expect(recorder.batches.map { $0.segments.map(\.text) } == [["a", "b"]])
        }
    }

    /// mix-dict-en-it on the rig: every decode of the take's window wrote the English remark and ended there, so the
    /// stop held that one line and printed it, and the 14 s of Italian after it never reached the text.
    @Test("at the stop, voice running on past the printed lines is decoded again from where they end", arguments: [false, true])
    func stopDecodesVoicePastPrintedLines(_ stopsRightAfterSpeech: Bool) async throws {
        let english = segment(0.6, 2.9, " Sorry, can you say that again?")
        let italian = segment(3.8, 17.6, " Se attraversate il mar Baltico settentrionale in inverno, controllate l'ubicazione della cabina.")
        let responses = stopsRightAfterSpeech ? [[english], [english], [italian]] : [[english], [italian]]
        let (loop, capture, script, recorder) = makeLoop(responses: responses, useVAD: true)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 6, secondsEach: 0.1, value: 0)
        capture.push([Float](repeating: 0.5, count: Int(2.3 * Double(sampleRate)))
            + [Float](repeating: 0, count: Int(0.9 * Double(sampleRate)))
            + [Float](repeating: 0.5, count: Int(13.8 * Double(sampleRate))))
        let decodedOnce = await eventually { await script.callCount == 1 }
        #expect(decodedOnce)

        capture.pushBuffers(count: stopsRightAfterSpeech ? 5 : 20, secondsEach: 0.1, value: 0)
        if stopsRightAfterSpeech { capture.pushBuffers(count: 3, secondsEach: 0.1, value: 0.5) }
        await loop.stop()
        _ = await runTask.outcome()

        let calls = await script.calls
        #expect(calls.count == responses.count)
        let heardSamples = Int((stopsRightAfterSpeech ? 18.4 : 19.6) * Double(sampleRate))
        let lastStart = calls.last.map { Double(heardSamples - $0.sampleCount) / Double(sampleRate) + Double($0.clip.first ?? 0) }
        #expect(abs((lastStart ?? 0) - 2.9) < 0.01, "the decode starts where the printed line ends")
        #expect(recorder.batches.map { $0.segments.map(\.text) } == [[english.text], [italian.text]])
    }

    /// The rig's one-word dictation ("Sì.", Alice) as captured: 85 ms buffers of digital silence, the word over six of
    /// them at these levels (dBFS), silence, the release. The take's one decode, at 1 s, ran over a window WhisperKit
    /// doesn't decode (no longer than its windowClipTime) and wrote nothing; the stop then read only the audio after it,
    /// the word's last frames, too short to count as voice, and the dictation inserted nothing.
    @Test("a word the take's decodes read without writing is decoded at the stop, over the whole span")
    func oneWordDictationIsDecodedAtTheStop() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [[], [segment(0.7, 1.1, " Sì.")]], useVAD: true)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)
        let levels: [Float] = [Float](repeating: -.infinity, count: 8) + [-57, -34, -17, -17, -43, -91]
            + [Float](repeating: -.infinity, count: 7)
        let buffers = levels.map { [Float](repeating: $0.isFinite ? pow(10, $0 / 20) : 0, count: 1_365) }
        for buffer in buffers.prefix(12) { capture.push(buffer) }
        let decodedMidTake = await eventually { await script.callCount == 1 }
        #expect(decodedMidTake)
        for buffer in buffers.dropFirst(12) { capture.push(buffer) }
        await loop.stop()
        _ = await runTask.outcome()

        let calls = await script.calls
        #expect(calls.count == 2)
        #expect(calls.last.map { $0.sampleCount == levels.count * 1_365 && $0.clip == [0] } == true, "the stop decodes from the take's start")
        #expect(calls.map(\.windowClipTime) == [DecodingOptions().windowClipTime, 0], "only the stop's decode reads a span under 1 s")
        #expect(recorder.batches.flatMap { $0.segments.map(\.text) } == [" Sì."])
    }

    @Test("stop decodes a last word spoken after a long pause and followed by stop within a second")
    func stopDecodesLastWordAfterPause() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [
                [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")],
                [segment(1, 2, "b"), segment(2, 3, "c"), segment(3, 3.5, "last")],
            ],
            useVAD: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.pushBuffers(count: 20, secondsEach: 0.1, value: 0)
        capture.pushBuffers(count: 4, secondsEach: 0.1, value: 0.5)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(await script.callCount == 2, "the last word sits in the newest second, which isVoiceDetected ignores")
        #expect(recorder.batches.last?.segments.map(\.text) == ["b", "c", "last"])
    }

    @Test("a one-window click at the end of a silent tail does not force the flush decode; two voiced windows do", arguments: [(1, 1), (2, 2)])
    func stopClickVersusWord(voicedWindows: Int, expectedCalls: Int) async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: [
                [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")],
                [segment(1, 2, "b"), segment(2, 3, "c"), segment(3, 3.5, "last")],
            ],
            useVAD: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0)
        capture.push(seconds: 3, value: 0.5)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.pushBuffers(count: 22, secondsEach: 0.1, value: 0)
        capture.pushBuffers(count: voicedWindows, secondsEach: 0.1, value: 0.5)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(await script.callCount == expectedCalls)
    }

    @Test("quiet speech over a quiet room is decoded and lands at stop")
    func quietSpeechIsHeard() async throws {
        let (loop, capture, script, recorder) = makeLoop(
            responses: Array(repeating: [segment(0, 3, "quiet words")], count: 8),
            useVAD: true
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        // −65 dB of room and −49 dB of voice: 0.25 on the relative scale, under WhisperKit's 0.3.
        for _ in 0..<8 {
            capture.pushBuffers(count: 1, secondsEach: 0.1, value: 0.000_56)
            capture.pushBuffers(count: 3, secondsEach: 0.1, value: 0.003_55)
        }
        let decoded = await eventually { await script.callCount >= 1 }
        #expect(decoded)
        await loop.stop()
        _ = await runTask.outcome()

        #expect(recorder.batches.flatMap(\.segments).map(\.text) == ["quiet words"])
    }

    @Test("cancelling the run releases the mic and skips the flush decode")
    func cancellationStopsCapture() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [
            [segment(0, 1, "a"), segment(1, 2, "b"), segment(2, 3, "c")],
            [segment(1, 2, "b"), segment(2, 3, "c"), segment(3, 3.5, "tail")],
        ])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 3, value: 0.5)
        let scriptCalledOnce = await eventually { await script.callCount == 1 }
        #expect(scriptCalledOnce)
        let oneBatchRecorded = await eventually { recorder.batches.count == 1 }
        #expect(oneBatchRecorded)

        capture.push(seconds: 0.5, value: 0.5)
        runTask.cancel()
        let outcome = await runTask.outcome()
        guard case .cancelled = outcome else {
            Issue.record("expected .cancelled, got \(String(describing: outcome))")
            return
        }

        #expect(capture.stopCount == 1, "a cancelled run releases the mic")
        #expect(await script.callCount == 1, "a cancelled run does not decode a flush")
        #expect(recorder.batches.count == 1, "a cancelled run promotes no tail")
    }

    @Test("stopping after a cancelled run stops capture once")
    func cancelThenStopStopsCaptureOnce() async throws {
        let (loop, capture, _, _) = makeLoop(responses: [])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        runTask.cancel()
        _ = await runTask.outcome()
        await loop.stop()
        #expect(capture.stopCount == 1)
    }

    @Test("cancelling after a stop stops capture once")
    func stopThenCancelStopsCaptureOnce() async throws {
        let (loop, capture, _, _) = makeLoop(responses: [])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        await loop.stop()
        let outcome = await runTask.outcome()
        runTask.cancel()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopCount == 1)
    }

    @Test("denied permission ends the run before capture starts")
    func permissionDenied() async throws {
        let (loop, capture, _, _) = makeLoop(responses: [], permissionGranted: false)
        let outcome = await loop.run()
        guard case .permissionDenied = outcome else {
            Issue.record("expected .permissionDenied, got \(String(describing: outcome))")
            return
        }
        #expect(!capture.installed)
    }

    @Test("cancel releases the mic and skips the flush decode a stop would run")
    func cancelSkipsTheFlush() async throws {
        let (loop, capture, script, recorder) = makeLoop(responses: [[segment(0, 0.5, "tail")]])
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 0.5, value: 0.5)
        await loop.cancel()

        let outcome = await runTask.outcome()
        guard case .cancelled = outcome else {
            Issue.record("expected .cancelled, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopCount == 1)
        #expect(await script.callCount == 0)
        #expect(recorder.batches.isEmpty)
    }

    @Test("a stop during the permission prompt keeps capture from starting after Allow")
    func stopDuringPermissionPromptWins() async throws {
        let prompt = PermissionPrompt()
        let (loop, capture, script, _) = makeLoop(responses: [], requestPermission: { await prompt.ask() })
        let runTask = LoopRun(loop)
        let promptIsShowing = await eventually { await prompt.isShowing }
        #expect(promptIsShowing)

        await loop.stop()
        await prompt.answer(true)

        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(!capture.installed, "no capture starts once the user has already stopped")
        #expect(await script.callCount == 0)
    }

    @Test("a stop while the mic prompt is unanswered ends the run before anyone answers it")
    func stopDuringPermissionPromptEndsTheRun() async throws {
        let prompt = PermissionPrompt()
        let (loop, capture, _, _) = makeLoop(responses: [], requestPermission: { await prompt.ask() })
        let ended = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        Task {
            let outcome = await loop.run()
            let stopped: Bool
            if case .stopped = outcome { stopped = true } else { stopped = false }
            ended.withLock { $0 = stopped }
        }
        let promptIsShowing = await eventually { await prompt.isShowing }
        #expect(promptIsShowing)

        await loop.stop()
        let promptEnded = await eventually { ended.withLock { $0 } != nil }
        #expect(promptEnded, "an unanswered prompt must not park the stop")
        #expect(ended.withLock { $0 } == true)

        await prompt.answer(true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!capture.installed)
    }

    private func loadingLoop(
        maxWindowSeconds: Double = 60,
        preModelSlackSeconds: Double = 5,
        waitsForModelOnStop: Bool = false,
        load: @escaping @Sendable () async throws -> Void
    ) -> (loop: StreamingRealtimeLoop, capture: FakeCapture, decodedSampleCounts: Awaitable<[Int]>) {
        let capture = FakeCapture()
        let decoded = Awaitable<[Int]>([])
        var config = StreamingRealtimeLoop.Configuration()
        config.useVAD = false
        config.maxWindowSeconds = maxWindowSeconds
        config.preModelSlackSeconds = preModelSlackSeconds
        config.waitsForModelOnStop = waitsForModelOnStop
        let loop = StreamingRealtimeLoop(
            configuration: config,
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                model: .loading {
                    try await load()
                    return .init(options: DecodingOptions()) { samples, _, _ in
                        decoded.update { $0.append(samples.count) }
                        return TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings())
                    }
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        return (loop, capture, decoded)
    }

    @Test("during the model load the loop holds at most a window of audio, cut in chunks, and decodes it once the model is in")
    func modelLoadHoldsAWindow() async throws {
        let loadGate = UninterruptibleGate()
        let (loop, capture, decoded) = loadingLoop(maxWindowSeconds: 4, preModelSlackSeconds: 1) { await loadGate.wait() }
        let runTask = LoopRun(loop)
        await loadGate.arrivals.wait(atLeast: 1, "the model load to start")
        #expect(capture.installed, "capture is up before the model")

        capture.pushBuffers(count: 5, secondsEach: 1, value: 0.5)
        #expect(loop.pendingSampleCount() == 5 * sampleRate, "held audio runs past the window until the slack is used up")
        capture.pushBuffers(count: 1, secondsEach: 1, value: 0.5)
        #expect(loop.pendingSampleCount() == 4 * sampleRate)
        #expect(decoded.value.isEmpty)

        loadGate.open()
        for await _ in loop.decoderReady {}
        await decoded.wait(until: { !$0.isEmpty }, "the first decode")
        #expect(decoded.value.first == 4 * sampleRate)
        #expect(await loop.windowStartOffsetSamples() == 2 * sampleRate, "the dropped seconds still count on the timeline")

        await loop.stop()
        _ = await runTask.outcome()
    }

    @Test("a stop during the model load cancels it and ends the run without a decode")
    func stopDuringModelLoad() async throws {
        let loadStarted = TestSignal()
        let (loop, capture, decoded) = loadingLoop {
            loadStarted.fire()
            try await Task.sleep(for: .seconds(3600))
        }
        let runTask = LoopRun(loop)
        await loadStarted.wait("the model load to start")
        capture.push(seconds: 2, value: 0.5)

        await loop.stop()

        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopCount == 1)
        #expect(decoded.value.isEmpty)
    }

    @Test("a stop that finishes the load waits for the model and decodes what was held")
    func finishingStopDecodesHeldAudio() async throws {
        let loadGate = UninterruptibleGate()
        let (loop, capture, decoded) = loadingLoop(waitsForModelOnStop: true) { await loadGate.wait() }
        let runTask = LoopRun(loop)
        await loadGate.arrivals.wait(atLeast: 1, "the model load to start")
        capture.push(seconds: 2, value: 0.5)

        await loop.stop()
        #expect(capture.stopCount == 1, "the mic stops at once")
        #expect(decoded.value.isEmpty)
        loadGate.open()

        let outcome = await runTask.outcome()
        guard case .stopped = outcome else {
            Issue.record("expected .stopped, got \(String(describing: outcome))")
            return
        }
        #expect(decoded.value == [2 * sampleRate])
    }

    @Test("a model that fails to load ends the run and stops capture")
    func modelLoadFailure() async throws {
        let (loop, capture, decoded) = loadingLoop { throw ScriptError() }
        let outcome = await LoopRun(loop).outcome()
        guard case .modelFailed(let error) = outcome else {
            Issue.record("expected .modelFailed, got \(String(describing: outcome))")
            return
        }
        #expect(error is ScriptError)
        #expect(capture.installed)
        #expect(capture.stopCount == 1)
        #expect(decoded.value.isEmpty)
    }

    @Test("a transcription error fails the run and stops capture")
    func transcribeFailureStopsCapture() async throws {
        let (loop, capture, _, _) = makeLoop(responses: [], failure: ScriptError())
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed }
        #expect(installedWait)

        capture.push(seconds: 2, value: 0.5)
        let outcome = await runTask.outcome()
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopped)
    }

    private struct TakeRig {
        let loop: StreamingRealtimeLoop
        let capture = FakeCapture()
        let recorder = EventRecorder()
        let backlog = LiveBacklog()
        let decoded = Awaitable<[Int]>([])

        init(useVAD: Bool, failuresAllowed: Int? = nil, decode: @escaping @Sendable (_ call: Int) throws -> [TranscriptionSegment]) {
            var config = StreamingRealtimeLoop.Configuration()
            config.useVAD = useVAD
            config.outlivesFailedDecodes = true
            config.failedDecodesAllowed = failuresAllowed
            loop = StreamingRealtimeLoop(
                configuration: config,
                dependencies: .init(
                    requestPermission: { true },
                    startCapture: { [capture] in capture.install($0) },
                    stopCapture: { [capture] in capture.markStopped() },
                    transcribe: { [decoded] samples, _, _ in
                        decoded.update { $0.append(samples.count) }
                        return TranscriptionResult(
                            text: "", segments: try decode(decoded.value.count), language: "en", timings: TranscriptionTimings()
                        )
                    },
                    tick: { try await Task.sleep(nanoseconds: 1_000_000) }
                ),
                backlog: backlog,
                onPartial: { _ in },
                onEnergy: { _ in },
                onConfirmed: { [recorder] in recorder.recordBatch($0) }
            )
        }
    }

    @Test("a take that keeps its audio goes on past a failed decode and reads its audio again, even in the silence after it")
    func failedDecodeIsReadAgain() async throws {
        let rig = TakeRig(useVAD: true) { call in
            if call == 1 { throw ScriptError() }
            return [segment(1, 2, "kept")]
        }
        let runTask = LoopRun(rig.loop)
        let installedWait = await eventually { [capture = rig.capture] in capture.installed }
        #expect(installedWait)

        rig.capture.push(seconds: 1, value: 0)
        rig.capture.push(seconds: 1, value: 0.5)
        await rig.decoded.wait(until: { $0.count == 1 }, "the decode that fails")
        rig.capture.pushBuffers(count: 10, secondsEach: 0.1, value: 0)
        await rig.decoded.wait(until: { $0.count == 2 }, "the decode after it")
        #expect(!rig.capture.stopped)
        #expect(rig.decoded.value.last == 3 * sampleRate)

        await rig.loop.stop()
        guard case .stopped = await runTask.outcome() else {
            Issue.record("a failed decode ended the take")
            return
        }
        #expect(rig.recorder.batches.flatMap { $0.segments.map(\.text) } == ["kept"])
        #expect(!rig.backlog.droppedAudio)
    }

    @Test("live text that a take feeds goes on past two failed decodes, and ends once every decode fails")
    func onlyLastingFailureEndsFedText() async throws {
        let rig = TakeRig(useVAD: false, failuresAllowed: 5) { call in
            if call != 3 { throw ScriptError() }
            return [segment(1, 2, "kept")]
        }
        let runTask = LoopRun(rig.loop)
        let installedWait = await eventually { [capture = rig.capture] in capture.installed }
        #expect(installedWait)
        for call in 1...8 {
            #expect(!rig.capture.stopped, "it goes on before failure \(call)")
            rig.capture.push(seconds: 2, value: 0.5)
            await rig.decoded.wait(until: { $0.count == call }, "decode \(call)")
        }

        guard case .failed = await runTask.outcome() else {
            Issue.record("five failures in a row have to end it")
            return
        }
        #expect(rig.capture.stopped)
    }

    @Test("a take whose last decode fails too says it dropped audio")
    func failedTailIsDropped() async throws {
        let rig = TakeRig(useVAD: false) { _ in throw ScriptError() }
        let runTask = LoopRun(rig.loop)
        let installedWait = await eventually { [capture = rig.capture] in capture.installed }
        #expect(installedWait)
        rig.capture.push(seconds: 2, value: 0.5)
        await rig.decoded.wait(until: { !$0.isEmpty }, "the first failed decode")

        await rig.loop.stop()
        guard case .stopped = await runTask.outcome() else {
            Issue.record("a failed decode ended the take")
            return
        }
        #expect(rig.backlog.droppedAudio)
    }

    @Test("only a take that keeps its audio goes on past a failed decode", arguments: [
        (StreamingPurpose.take, true, true), (.take, false, false), (.dictation, true, false), (.captions, false, false),
    ])
    func whoOutlivesFailedDecodes(purpose: StreamingPurpose, keepsAudio: Bool, outlives: Bool) {
        let configuration = StreamingTranscriptionSession.loopConfiguration(
            engine: .whisperKit, wantsConfirmedAudio: false, waitsForModelOnStop: false, purpose: purpose, keepsAudio: keepsAudio
        )
        #expect(configuration.outlivesFailedDecodes == outlives)
        #expect(configuration.failedDecodesAllowed == nil)
    }

    @Test("the live text of a meeting, fed by a take that keeps its own audio, goes on past a failed decode but not past thirty")
    func fedLiveTextOutlivesAHiccup() {
        #expect(CaptionCapture.fed(by: LiveTakeFeed()).isFedByTake)
        let configuration = StreamingTranscriptionSession.loopConfiguration(
            engine: .whisperKit, wantsConfirmedAudio: false, waitsForModelOnStop: false, purpose: .captions, isFedByTake: true
        )
        #expect(configuration.outlivesFailedDecodes)
        #expect(configuration.failedDecodesAllowed == 30)
    }
}

private final class EndSignal: Sendable {
    private let handler = OSAllocatedUnfairLock<(@Sendable (any Error) -> Void)?>(initialState: nil)

    func register(_ new: @escaping @Sendable (any Error) -> Void) {
        handler.withLock { $0 = new }
    }

    var registered: Bool { handler.withLock { $0 != nil } }

    func end(_ error: any Error = ScriptError()) {
        handler.withLock { $0 }?(error)
    }
}

@Suite("Streaming loop capture end")
struct StreamingLoopCaptureEndTests {
    private func endingLoop(_ signal: EndSignal, _ capture: FakeCapture) -> StreamingRealtimeLoop {
        StreamingRealtimeLoop(
            configuration: .init(),
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                whenCaptureEnds: { signal.register($0) },
                transcribe: { _, _, _ in TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings()) },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
    }

    @Test("a capture that ends by itself fails the run with its error and stops capture once")
    func endFailsTheRun() async {
        let signal = EndSignal()
        let capture = FakeCapture()
        let runTask = LoopRun(endingLoop(signal, capture))
        let installedWait = await eventually { capture.installed && signal.registered }
        #expect(installedWait)
        signal.end()
        signal.end()
        guard case .failed(let error) = await runTask.outcome() else {
            Issue.record("expected .failed")
            return
        }
        #expect(error is ScriptError)
        #expect(capture.stopCount == 1)
    }

    @Test("an end that arrives after a stop is ignored")
    func endAfterStopIsIgnored() async {
        let signal = EndSignal()
        let capture = FakeCapture()
        let loop = endingLoop(signal, capture)
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed && signal.registered }
        #expect(installedWait)
        await loop.stop()
        signal.end()
        guard case .stopped = await runTask.outcome() else {
            Issue.record("expected .stopped")
            return
        }
        #expect(capture.stopCount == 1)
    }

    @Test("an end while the model is still loading fails the run without waiting for it")
    func endDuringModelLoad() async {
        let signal = EndSignal()
        let capture = FakeCapture()
        let loop = StreamingRealtimeLoop(
            configuration: .init(),
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                whenCaptureEnds: { signal.register($0) },
                model: .loading {
                    try await Task.sleep(for: .seconds(600))
                    throw ScriptError()
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        let runTask = LoopRun(loop)
        let installedWait = await eventually { capture.installed && signal.registered }
        #expect(installedWait)
        signal.end()
        let outcome = await runTask.outcome()
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(String(describing: outcome))")
            return
        }
        #expect(capture.stopCount == 1)
    }
}

@Suite("Streaming loop capture end, held words and races")
struct StreamingLoopCaptureEndRaceTests {
    private func heldLoop(_ signal: EndSignal) -> (StreamingRealtimeLoop, FakeCapture, TranscribeScript, EventRecorder) {
        let capture = FakeCapture()
        let script = TranscribeScript(responses: [[segment(0, 1, " one"), segment(1, 2, " two"), segment(2, 3, " three")]])
        let recorder = EventRecorder()
        var config = StreamingRealtimeLoop.Configuration()
        config.useVAD = false
        let loop = StreamingRealtimeLoop(
            configuration: config,
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                whenCaptureEnds: { signal.register($0) },
                transcribe: { samples, options, _ in try await script.invoke(samples, options) },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { recorder.recordPartial($0) },
            onEnergy: { _ in },
            onConfirmed: { recorder.recordBatch($0) }
        )
        return (loop, capture, script, recorder)
    }

    @Test("an end confirms the held words the way a stop does, then fails", .timeLimit(.minutes(1)), arguments: [false, true])
    func endFlushesHeldWords(ending: Bool) async {
        let signal = EndSignal()
        let (loop, capture, script, recorder) = heldLoop(signal)
        let run = LoopRun(loop)
        _ = await eventually { capture.installed && signal.registered }
        capture.push(seconds: 3, value: 0.5)
        _ = await eventually { await script.callCount >= 1 && recorder.batches.count >= 1 }
        if ending { signal.end() } else { await loop.stop() }
        let outcome = await run.outcome()
        if ending {
            guard case .failed = outcome else {
                Issue.record("expected .failed, got \(String(describing: outcome))")
                return
            }
        }
        #expect(recorder.batches.flatMap { $0.segments.map(\.text) } == [" one", " two", " three"])
    }

    @Test("an end that arrives after a stop is ignored even while a decode is still running", .timeLimit(.minutes(1)))
    func endAfterStopDuringDecode() async throws {
        let signal = EndSignal()
        let capture = FakeCapture()
        let gate = UninterruptibleGate()
        var config = StreamingRealtimeLoop.Configuration()
        config.useVAD = false
        let loop = StreamingRealtimeLoop(
            configuration: config,
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: { capture.install($0) },
                stopCapture: { capture.markStopped() },
                whenCaptureEnds: { signal.register($0) },
                transcribe: { _, _, _ in
                    await gate.wait()
                    return TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings())
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        let run = LoopRun(loop)
        _ = await eventually { capture.installed && signal.registered }
        capture.push(seconds: 2, value: 0.5)
        await gate.arrivals.wait(atLeast: 1, "the decode to park")
        await loop.stop()
        signal.end()
        try await Task.sleep(for: .milliseconds(20))
        gate.open()
        guard case .stopped = await run.outcome() else {
            Issue.record("a late end turned a stop into a failure")
            return
        }
    }

    @Test("an end that lands while the capture is still starting fails the run once it is up", .timeLimit(.minutes(1)))
    func endDuringStart() async throws {
        let signal = EndSignal()
        let capture = FakeCapture()
        let loop = StreamingRealtimeLoop(
            configuration: .init(),
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { true },
                startCapture: {
                    capture.install($0)
                    signal.end()
                    try await Task.sleep(for: .milliseconds(20))
                },
                stopCapture: { capture.markStopped() },
                whenCaptureEnds: { signal.register($0) },
                transcribe: { _, _, _ in TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings()) },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        guard case .failed = await LoopRun(loop).outcome() else {
            Issue.record("the end during the start was lost")
            return
        }
        #expect(capture.stopCount == 1)
    }
}
