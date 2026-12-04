import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

private let streamingSampleRate = 16_000

private struct StreamingLogFailure: Error {}

private final class FakeStreamingCapture: Sendable {
    // A named struct, not a tuple: a tuple element is lowered at the lock's opaque abstraction, so every `withLock` adds a reabstraction-thunk pair to the callback.
    private struct State {
        var callback: (@Sendable ([Float]) -> Bool)?
        var installed = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ callback: @escaping @Sendable ([Float]) -> Bool) {
        state.withLock { $0 = State(callback: callback, installed: true) }
    }

    var installed: Bool { state.withLock { $0.installed } }

    func push(seconds: Double, value: Float) {
        let callback = state.withLock { $0.callback }
        _ = callback?([Float](repeating: value, count: Int(seconds * Double(streamingSampleRate))))
    }
}

@Suite("Streaming logging", .serialized)
struct StreamingLoggingTests {
    private func withSink(_ body: (CapturingDiagnosticsSink) async throws -> Void) async rethrows {
        let sink = CapturingDiagnosticsSink()
        try await ParolaLog.withSink(sink) { try await body(sink) }
    }

    private func streamingRecords(
        _ sink: CapturingDiagnosticsSink, message: String
    ) -> [LogRecord] {
        sink.records.filter { $0.category == .streaming && $0.message.rendered == message }
    }

    private func awaitRecord(
        _ sink: CapturingDiagnosticsSink, message: String
    ) async -> LogRecord? {
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            if let record = streamingRecords(sink, message: message).first { return record }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return streamingRecords(sink, message: message).first
    }

    private func temporaryStore() -> (store: ModelStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-streaming-logging-\(UUID().uuidString)", isDirectory: true)
        return (ModelStore(modelsDirectory: directory), directory)
    }

    // MARK: - Session

    @Test("a model whose engine can't stream is refused with a notice")
    func nonStreamingEngineRefused() async throws {
        try await withSink { sink in
            let (store, directory) = temporaryStore()
            defer { try? FileManager.default.removeItem(at: directory) }
            let session = StreamingTranscriptionSession(modelStore: store)
            do {
                _ = try await session.start(
                    options: TranscriptionOptions(model: "nvidia_parakeet-tdt-0.6b-v2")
                )
                Issue.record("expected ParolaError to be thrown")
            } catch is ParolaError {
            } catch {
                Issue.record("expected ParolaError but got \(error)")
            }
            let record = try #require(streamingRecords(sink, message: "engine parakeet cannot stream").first)
            #expect(record.level == .notice)
            #expect(record.fields.isEmpty)
            #expect(streamingRecords(sink, message: "streaming session starting on whisperkit").isEmpty)
        }
    }

    @Test("an accepted start reports the session and its model")
    func acceptedStartReported() async throws {
        try await withSink { sink in
            let (store, directory) = temporaryStore()
            defer { try? FileManager.default.removeItem(at: directory) }
            try store.seedInstalledModel("openai_whisper-tiny")
            let session = StreamingTranscriptionSession(
                modelStore: store, modelCache: .shared,
                capture: { _ in .init(requestPermission: { true }, deniedText: "", start: { _ in }, stop: {}) }
            )
            // The seeded directory holds no weights, so the model load fails offline right after.
            do {
                _ = try await session.start(options: TranscriptionOptions(model: "openai_whisper-tiny"))
                Issue.record("expected a throw but none occurred")
            } catch {
            }
            let record = try #require(
                streamingRecords(sink, message: "streaming session starting on whisperkit").first
            )
            #expect(record.level == .info)
            #expect(record.fields[.model]?.text == "openai_whisper-tiny")
            #expect(record.formattedLine.contains("/") == false)
        }
    }

    // MARK: - Realtime loop

    private func makeLoop(
        transcribeFailure: (any Error)? = nil,
        startFailure: (any Error)? = nil,
        permissionGranted: Bool = true
    ) -> (loop: StreamingRealtimeLoop, capture: FakeStreamingCapture) {
        let capture = FakeStreamingCapture()
        var config = StreamingRealtimeLoop.Configuration()
        config.useVAD = false
        let loop = StreamingRealtimeLoop(
            configuration: config,
            decodingOptions: DecodingOptions(),
            dependencies: .init(
                requestPermission: { permissionGranted },
                startCapture: { callback in
                    if let startFailure { throw startFailure }
                    capture.install(callback)
                },
                stopCapture: {},
                transcribe: { _, _, _ in
                    if let transcribeFailure { throw transcribeFailure }
                    return TranscriptionResult(
                        text: "", segments: [], language: "en", timings: TranscriptionTimings()
                    )
                },
                tick: { try await Task.sleep(nanoseconds: 1_000_000) }
            ),
            onPartial: { _ in },
            onEnergy: { _ in },
            onConfirmed: { _ in }
        )
        return (loop, capture)
    }

    @Test("a denied microphone is a notice, not an error")
    func micPermissionDenied() async throws {
        try await withSink { sink in
            let (loop, _) = makeLoop(permissionGranted: false)
            _ = await loop.run()
            let record = try #require(streamingRecords(sink, message: "microphone permission denied").first)
            #expect(record.level == .notice)
            #expect(record.fields.isEmpty)
        }
    }

    @Test("a capture that won't start is logged with its error")
    func captureStartFailure() async throws {
        try await withSink { sink in
            let (loop, _) = makeLoop(startFailure: StreamingLogFailure())
            _ = await loop.run()
            let record = try #require(
                streamingRecords(sink, message: "streaming capture failed to start").first
            )
            #expect(record.level == .error)
            #expect(record.fields[.error] != nil)
            #expect(record.fields[.elapsed] == nil)
        }
    }

    @Test("a failed iteration is logged once with how long the loop ran")
    func iterationFailure() async throws {
        try await withSink { sink in
            let (loop, capture) = makeLoop(transcribeFailure: StreamingLogFailure())
            let runTask = Task { await loop.run() }
            let deadline = ContinuousClock.now + .seconds(120)
            while !capture.installed, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            guard capture.installed else {
                runTask.cancel()
                _ = await runTask.value
                Issue.record("capture never installed")
                return
            }
            capture.push(seconds: 2, value: 0.5)
            _ = await runTask.value
            let records = streamingRecords(sink, message: "streaming iteration failed")
            #expect(records.count == 1)
            let record = try #require(records.first)
            #expect(record.level == .error)
            #expect(record.fields[.error] != nil)
            #expect(record.fields[.elapsed] != nil)
        }
    }

    @Test("a model load that outlasts the buffer is reported once, with how much audio it dropped")
    func overflowedModelLoadReported() async throws {
        try await withSink { sink in
            let capture = FakeStreamingCapture()
            let loadGate = UninterruptibleGate()
            var config = StreamingRealtimeLoop.Configuration()
            config.useVAD = false
            config.maxWindowSeconds = 2
            config.preModelSlackSeconds = 1
            let loop = StreamingRealtimeLoop(
                configuration: config,
                dependencies: .init(
                    requestPermission: { true },
                    startCapture: { capture.install($0) },
                    stopCapture: {},
                    model: .loading {
                        await loadGate.wait()
                        return .init(options: DecodingOptions()) { _, _, _ in
                            TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings())
                        }
                    },
                    tick: { try await Task.sleep(nanoseconds: 1_000_000) }
                ),
                onPartial: { _ in },
                onEnergy: { _ in },
                onConfirmed: { _ in }
            )
            let run = GuardedTask { await loop.run() }
            await loadGate.arrivals.wait(atLeast: 1, "the model load to start")
            capture.push(seconds: 3, value: 0.5)
            capture.push(seconds: 1, value: 0.5)

            loadGate.open()
            for await _ in loop.decoderReady {}
            capture.push(seconds: 3, value: 0.5)
            await loop.stop()
            _ = try await run.value("the run to end")

            let records = streamingRecords(
                sink, message: "the model load outlasted the audio buffer, so its oldest audio was dropped"
            )
            #expect(records.count == 1)
            #expect(records.first?.level == .notice)
            #expect(records.first?.fields[.audioSeconds] == .seconds(2))
        }
    }

    @Test("a stop that gives up waiting for the model is reported once, with how long it waited")
    func modelWaitGiveUpReported() async throws {
        try await withSink { sink in
            let capture = FakeStreamingCapture()
            let clock = TestClock()
            let loadStarted = TestSignal()
            var config = StreamingRealtimeLoop.Configuration()
            config.useVAD = false
            config.waitsForModelOnStop = true
            let loop = StreamingRealtimeLoop(
                configuration: config,
                dependencies: .init(
                    requestPermission: { true },
                    startCapture: { capture.install($0) },
                    stopCapture: {},
                    model: .loading {
                        loadStarted.fire()
                        try await Task.sleep(for: .seconds(3600))
                        return .init(options: DecodingOptions()) { _, _, _ in
                            TranscriptionResult(text: "", segments: [], language: "en", timings: TranscriptionTimings())
                        }
                    },
                    tick: { try await Task.sleep(nanoseconds: 1_000_000) }
                ),
                clock: clock,
                onPartial: { _ in },
                onEnergy: { _ in },
                onConfirmed: { _ in }
            )
            let run = GuardedTask { await loop.run() }
            await loadStarted.wait("the model load to start")
            capture.push(seconds: 1, value: 0.5)

            await loop.stop()
            await clock.waitForSleeper()
            clock.advance(by: .seconds(120))

            let outcome = try await run.value("the run to end")
            guard case .stoppedWithoutModel? = outcome else {
                Issue.record("expected .stoppedWithoutModel, got \(String(describing: outcome))")
                return
            }
            let records = streamingRecords(sink, message: "a stopped take gave up waiting for its model")
            #expect(records.count == 1)
            #expect(records.first?.level == .notice)
            #expect(records.first?.fields[.elapsed] == .duration(.seconds(120)))
        }
    }

    @Test("polling the capture leaves its callback one frame deep")
    func pollingDoesNotNestTheCallback() {
        let capture = FakeStreamingCapture()
        let depths = OSAllocatedUnfairLock<[Int]>(initialState: [])
        capture.install { _ in
            depths.withLock { $0.append(Thread.callStackSymbols.count) }
            return true
        }
        capture.push(seconds: 0, value: 0)
        for _ in 0..<200 { _ = capture.installed }
        capture.push(seconds: 0, value: 0)
        let measured = depths.withLock { $0 }
        #expect(measured.count == 2)
        #expect(measured.first == measured.last)
    }

    // MARK: - Model cache

    @Test("a load failure the borrowers already saw is still reported once")
    func cachedLoadFailureReported() async throws {
        try await withSink { sink in
            let cache = StreamingModelCache { _, _, _ in throw StreamingLogFailure() }
            let (store, directory) = temporaryStore()
            defer { try? FileManager.default.removeItem(at: directory) }
            do {
                _ = try await cache.borrow("openai_whisper-tiny", store: store)
                Issue.record("expected StreamingLogFailure to be thrown")
            } catch is StreamingLogFailure {
            } catch {
                Issue.record("expected StreamingLogFailure but got \(error)")
            }
            let record = try #require(await awaitRecord(sink, message: "model load failed"))
            #expect(record.level == .error)
            #expect(record.fields[.model]?.text == "openai_whisper-tiny")
            #expect(record.fields[.error] != nil)
        }
    }

    @Test("a cancelled load is not reported as a failure")
    func cancelledLoadNotReported() async throws {
        try await withSink { sink in
            let cache = StreamingModelCache { _, _, _ in throw CancellationError() }
            let (store, directory) = temporaryStore()
            defer { try? FileManager.default.removeItem(at: directory) }
            do {
                _ = try await cache.borrow("openai_whisper-tiny", store: store)
                Issue.record("expected CancellationError to be thrown")
            } catch is CancellationError {
            } catch {
                Issue.record("expected CancellationError but got \(error)")
            }
            try await Task.sleep(for: .milliseconds(50))
            #expect(streamingRecords(sink, message: "model load failed").isEmpty)
        }
    }

    @Test("a lease returned with none out is reported as a fault and changes nothing")
    func strayLeaseReturnReported() async throws {
        try await withSink { sink in
            let cache = StreamingModelCache { _, _, _ in throw StreamingLogFailure() }
            await cache.returnLease("openai_whisper-tiny")
            let record = try #require(
                streamingRecords(sink, message: "a model lease came back with none out").first
            )
            #expect(record.level == .fault)
            #expect(record.fields[.model]?.text == "openai_whisper-tiny")
            #expect(await cache.leaseCount(for: "openai_whisper-tiny") == 0)
        }
    }

    // MARK: - Source pins

    // The live-session seams need a loaded WhisperKit model and a running mic, so they are pinned in source.
    private func streamingSource(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "Tests/ParolaCoreTests/StreamingLoggingTests.swift",
            with: "Sources/ParolaCore/Engine/\(name).swift"
        )
        let source = try String(contentsOfFile: path, encoding: .utf8)
        return source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func expectCalls(_ calls: [String], in source: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for call in calls {
            #expect(source.contains(call), "missing log site: \(call)", sourceLocation: sourceLocation)
        }
    }

    @Test("the streaming session logs its lifecycle transitions and nothing per-partial")
    func sessionSites() throws {
        let source = try streamingSource("StreamingTranscriptionSession")
        expectCalls([
            #"ParolaLog.fault(.streaming, "start called while a session was already running")"#,
            #"ParolaLog.notice(.streaming, "engine \(variant.engineID) cannot stream")"#,
            #"ParolaLog.info( .streaming, "streaming session starting on whisperkit", [.model: .safe(ModelToken(modelName))]"#,
            #"ParolaLog.error( .streaming, "tokenizer was nil after model load", [.model: .safe(ModelToken(modelName))]"#,
            #"ParolaLog.error(.streaming, "model download failed, the take records on without it", [.error: .error(error)])"#,
            #"ParolaLog.error(.streaming, "streaming failed", failureFields(error))"#,
            #"if loop != nil { ParolaLog.error(.streaming, "streaming loop ended without a stop request") }"#,
            #"var fields: [LogField: LogValue] = [.error: .error(error)] if let startedAt { fields[.elapsed] = .duration(startedAt.duration(to: .now)) }"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 7)
    }

    @Test("the realtime loop logs the three run outcomes, a cut model-load buffer, a model it gave up on, a failed line check, and nothing per-iteration")
    func loopSites() throws {
        let source = try streamingSource("StreamingRealtimeLoop")
        expectCalls([
            #"ParolaLog.notice(.streaming, "microphone permission denied")"#,
            #"ParolaLog.error(.streaming, "streaming capture failed to start", [.error: .error(error)])"#,
            #"ParolaLog.error( .streaming, "streaming iteration failed", [.elapsed: .duration(startedAt.duration(to: .now)), .error: .error(error)]"#,
            #"ParolaLog.notice( .streaming, "the model load outlasted the audio buffer, so its oldest audio was dropped", [.audioSeconds: .seconds(Double(dropped) / Double(config.sampleRate))]"#,
            #"ParolaLog.notice( .streaming, "a stopped take gave up waiting for its model", [.elapsed: .duration(config.maxModelWaitOnStop)]"#,
            #"ParolaLog.error(.streaming, "checking lines before they print failed", [.error: .error(error)])"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 6)
    }

    @Test("the model cache reports a swallowed load failure, each unload and a stray lease with the model and nothing else")
    func cacheSites() throws {
        let source = try streamingSource("StreamingModelCache")
        expectCalls([
            #"if !isCancellation(error) { ParolaLog.error( .streaming, "model load failed", [.model: .safe(ModelToken(modelName)), .error: .error(error)]"#,
            #"ParolaLog.info( .streaming, "model unloaded after idle", [.model: .safe(ModelToken(name)), .elapsed: .duration(idleTimeout)]"#,
            #"ParolaLog.notice(.streaming, "model unloaded under memory pressure", [.model: .safe(ModelToken(name))])"#,
            #"ParolaLog.fault(.streaming, "a model lease was dropped without release", [.model: .safe(ModelToken(modelName))])"#,
            #"ParolaLog.fault(.streaming, "a model lease came back with none out", [.model: .safe(ModelToken(modelName))])"#,
        ], in: source)
        #expect(source.components(separatedBy: "ParolaLog.").count - 1 == 5)
    }

    private func callArguments(startingAt text: String) -> String {
        var depth = 0
        var call = ""
        for character in text {
            call.append(character)
            if character == "(" { depth += 1 }
            if character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
        }
        return call
    }

    @Test("no streaming site hands an error's localized description to the log")
    func streamingNeverLogsLocalizedDescriptions() throws {
        for name in ["StreamingTranscriptionSession", "StreamingRealtimeLoop", "StreamingModelCache"] {
            let source = try streamingSource(name)
            for chunk in source.components(separatedBy: "ParolaLog.").dropFirst() {
                let call = callArguments(startingAt: chunk)
                #expect(
                    call.contains("localizedDescription") == false,
                    "\(name) logs an error's localized description"
                )
            }
        }
    }
}
