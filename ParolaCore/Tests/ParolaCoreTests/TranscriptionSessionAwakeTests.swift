import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Transcription keeps the Mac awake")
struct TranscriptionSessionAwakeTests {
    /// Counts the holds taken and let go, as the power assertions would.
    final class AwakeLog: Sendable {
        private let counts = OSAllocatedUnfairLock(initialState: (taken: 0, released: 0))

        var taken: Int { counts.withLock { $0.taken } }
        var released: Int { counts.withLock { $0.released } }

        var keepAwake: KeepAwake {
            KeepAwake { [counts] _ in
                counts.withLock { $0.taken += 1 }
                return { counts.withLock { $0.released += 1 } }
            }
        }
    }

    actor HoldCheckingTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        let log: AwakeLog
        let fails: Bool
        private(set) var heldWhileRunning = false
        private var loaded: String?

        init(log: AwakeLog, fails: Bool = false) {
            self.log = log
            self.fails = fails
        }

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            heldWhileRunning = log.taken == 1 && log.released == 0
            if fails { throw ParolaError.transcriptionFailed("engine broke") }
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private func run(failing: Bool) async throws -> (AwakeLog, HoldCheckingTranscriber, Bool) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-awake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("talk.wav")
        try Data("RIFFstub".utf8).write(to: file)
        let log = AwakeLog()
        let engine = HoldCheckingTranscriber(log: log, fails: failing)
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        let session = TranscriptionSession(
            modelStore: store, registry: registry, fileReadClock: ContinuousClock(), keepAwake: log.keepAwake
        )
        let succeeded = (try? await session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny")
        )) != nil
        return (log, engine, succeeded)
    }

    @Test("a run holds off idle sleep while it transcribes and lets go when it ends, failed or not", arguments: [false, true])
    func runHoldsAndReleases(failing: Bool) async throws {
        let (log, engine, succeeded) = try await run(failing: failing)

        #expect(succeeded == !failing)
        #expect(await engine.heldWhileRunning)
        #expect(log.taken == 1)
        #expect(log.released == 1)
    }
}
