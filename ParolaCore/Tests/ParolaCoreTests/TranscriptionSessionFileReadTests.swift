import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

@Suite("Transcription session file-read deadline", .serialized)
struct TranscriptionSessionFileReadTests {
    actor StubTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private var loaded: String?

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(
            url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers
        ) async throws -> Transcript {
            Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en",
                modelName: loaded ?? "?",
                sourceURL: url,
                durationSeconds: 1
            )
        }
    }

    /// Stands in for a volume pulled after the readability gate has already passed: the file the
    /// energy probe reaches for is a FIFO nothing will ever write to.
    actor SwapsTheFileForAFifo: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        let swapped = TestSignal()
        private var loaded: String?

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(
            url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers
        ) async throws -> Transcript {
            try FileManager.default.removeItem(at: url)
            guard mkfifo(url.path, 0o644) == 0 else {
                throw ParolaError.ioError("could not create the FIFO the test needs")
            }
            swapped.fire()
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en",
                modelName: loaded ?? "?",
                sourceURL: url,
                durationSeconds: 1
            )
        }
    }

    private func makeSession(
        in directory: URL,
        transcriber: (any Transcriber)? = nil,
        fileReadDeadline: Duration = .seconds(3),
        fileReadClock: any Clock<Duration> = ContinuousClock(),
        abandonGrace: Duration = .seconds(5)
    ) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        let stub = transcriber ?? StubTranscriber()
        await registry.register(
            engineID: .whisperKit,
            capabilities: .whisperKitDefaults
        ) { _ in stub }
        let store = ModelStore(modelsDirectory: directory)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(
            modelStore: store,
            registry: registry,
            fileReadDeadline: fileReadDeadline,
            abandonGrace: abandonGrace,
            fileReadClock: fileReadClock
        )
    }

    /// A FIFO with no writer parks `open()` exactly the way a TCC-denied folder or a stalled
    /// share does, and neither one can be cancelled out of.
    @Test("a file that never opens fails the run and leaves the next one free to start")
    func wedgedOpenFailsAndFreesThePipeline() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-fileread-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wedged = dir.appendingPathComponent("wedged.wav")
        #expect(mkfifo(wedged.path, 0o644) == 0, "could not create the FIFO the test needs")

        let readable = dir.appendingPathComponent("readable.wav")
        try Data("RIFFstub".utf8).write(to: readable)

        let clock = TestClock()
        let session = try await makeSession(in: dir, fileReadClock: clock)
        let options = TranscriptionOptions(model: "openai_whisper-tiny")

        await FIFOFixture.holding(wedged) {
            let run = GuardedTask {
                try await session.transcribe(source: FileAudioSource(url: wedged), options: options)
            }
            await clock.waitForSleeper()
            clock.advance(by: .seconds(3))
            do {
                if try await run.value("the run on a file that never opens to give up") != nil {
                    Issue.record("a run on a file that never opens should fail")
                }
            } catch ParolaError.fileReadTimedOut(let name) {
                #expect(name == "wedged.wav")
            } catch {
                Issue.record("expected fileReadTimedOut, got \(error)")
            }
        }

        let next = GuardedTask {
            try await session.transcribe(source: FileAudioSource(url: readable), options: options)
        }
        let transcript = try await next.value("the next run to start once the wedged one gave up")
        #expect(transcript?.segments.count == 1)
    }

    @Test("cancelling inside the gate hands the slot over without waiting out the deadline")
    func cancelInsideTheGateFreesTheSlot() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-gatecancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wedged = dir.appendingPathComponent("wedged.wav")
        try Data("RIFFstub".utf8).write(to: wedged)
        let readable = dir.appendingPathComponent("readable.wav")
        try Data("RIFFstub".utf8).write(to: readable)

        let session = try await makeSession(
            in: dir, fileReadDeadline: .seconds(3600), abandonGrace: .milliseconds(200)
        )
        let inGate = TestSignal()
        let unpark = DispatchSemaphore(value: 0)
        defer { unpark.signal() }
        await session.useReadabilityProbe { url in
            guard url.lastPathComponent == "wedged.wav" else { return FileAudioSource(url: url).synchronousDuration() }
            inGate.fire()
            unpark.wait()
            return nil
        }
        let options = TranscriptionOptions(model: "openai_whisper-tiny")

        let cancelled = Task {
            try await session.transcribe(source: FileAudioSource(url: wedged), options: options)
        }
        await inGate.wait("the run to park inside the readability gate")
        cancelled.cancel()

        let next = GuardedTask {
            try await session.transcribe(source: FileAudioSource(url: readable), options: options)
        }
        let transcript = try await next.value("the next run to take the slot while the cancelled one is parked")
        #expect(transcript?.segments.count == 1)
    }

    @Test("a cancel inside the gate that outlasts its deadline ends the run as cancelled, not timed out")
    func cancelInsideTheGateIsNotATimeout() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-gatecancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wedged = dir.appendingPathComponent("wedged.wav")
        try Data("RIFFstub".utf8).write(to: wedged)

        let clock = TestClock()
        let session = try await makeSession(in: dir, fileReadClock: clock)
        let inGate = TestSignal()
        let unpark = DispatchSemaphore(value: 0)
        defer { unpark.signal() }
        await session.useReadabilityProbe { _ in
            inGate.fire()
            unpark.wait()
            return nil
        }
        let options = TranscriptionOptions(model: "openai_whisper-tiny")

        let run = GuardedTask {
            try await session.transcribe(source: FileAudioSource(url: wedged), options: options)
        }
        await inGate.wait("the run to park inside the readability gate")
        await clock.waitForSleeper()
        run.cancel()
        clock.advance(by: .seconds(3))

        await #expect(throws: CancellationError.self) { try await run.value("the cancelled run to end") }
    }

    @Test("a file that stops reading after the gate skips the energy pass instead of parking")
    func wedgedEnergyProbeSkipsInsteadOfParking() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-energy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioURL = dir.appendingPathComponent("vanishes.wav")
        try Data("RIFFstub".utf8).write(to: audioURL)

        let clock = TestClock()
        let swapper = SwapsTheFileForAFifo()
        let session = try await makeSession(in: dir, transcriber: swapper, fileReadClock: clock)
        let sink = CapturingDiagnosticsSink()
        let transcript = try await FIFOFixture.holding(audioURL) {
            let run = GuardedTask {
                try await ParolaLog.withSink(sink) {
                    try await session.transcribe(
                        source: FileAudioSource(url: audioURL),
                        options: TranscriptionOptions(model: "openai_whisper-tiny")
                    )
                }
            }
            await swapper.swapped.wait("the engine to swap the file for a FIFO")
            await clock.waitForSleeper()
            clock.advance(by: .seconds(3))
            await clock.waitForSleeper()
            clock.advance(by: .seconds(3))
            return try await run.value("the run to finish while its file no longer reads")
        }
        #expect(transcript?.segments.count == 1)
        let skipped = sink.records.contains { $0.message.rendered == "skipped the energy pass: the file stopped reading" }
        #expect(skipped)
    }
}
