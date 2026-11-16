import AVFoundation
import Foundation
import Testing
import WhisperKit
@testable import ParolaCore

@Suite("Transcribing a file macOS stops decoding partway", .serialized)
struct TranscriptionSessionDecodeFallbackTests {
    /// Reads the file the way the Whisper engine does, so Apple's decoder fails here exactly as it does there.
    actor ReadingTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private(set) var readURLs: [URL] = []
        private(set) var samplesRead = 0
        private var loaded: String?
        private let failure: ParolaError?

        init(failure: ParolaError? = nil) { self.failure = failure }

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            readURLs.append(url)
            let samples = try await WhisperKitTranscriber.loadSamples(url: url, channelMode: .sumChannels(nil), deadline: .seconds(30))
            samplesRead = samples.count
            if let failure { throw failure }
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private let fixture = Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "m4a")

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-decode-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func session(in dir: URL, engine: ReadingTranscriber, ffmpeg: String?) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(
            modelStore: store, registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { ffmpeg }
        )
    }

    @Test("macOS refuses the fixture's 1,100-byte AAC packet partway through")
    func fixtureStopsApplesDecoder() throws {
        #expect(DecodeCheck.stopsPartway(try #require(fixture)))
    }

    @Test("the file is read whole through ffmpeg, keeps its own name as the source, and the copy is gone after",
          .enabled(if: MediaConversion.ffmpegPath() != nil))
    func readThroughFFmpeg() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try #require(fixture)
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: MediaConversion.ffmpegPath())

        let transcript = try await session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny")
        )

        let urls = await engine.readURLs
        #expect(urls.count == 2)
        let copy = try #require(urls.last)
        #expect(copy.pathExtension == "wav")
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(abs(await engine.samplesRead - 49_152) <= 1_024)
        #expect(transcript.sourceURL == file)
    }

    @Test("with no ffmpeg, it fails saying macOS can't decode part of it and how to fix that")
    func noFFmpegSaysHowToProceed() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let error = await #expect(throws: ParolaError.self) {
            try await session.transcribe(
                source: FileAudioSource(url: try #require(fixture)), options: TranscriptionOptions(model: "openai_whisper-tiny")
            )
        }
        guard case .unreadableFile(let name, let reason)? = error else {
            Issue.record("expected unreadableFile, got \(String(describing: error))")
            return
        }
        #expect(name == "oversized-aac-packet.m4a")
        #expect(reason == FixedFailureText.audioPartlyUndecodable)
        #expect(await engine.readURLs.count == 1)
    }

    @Test("an engine failure on a file macOS decodes to the end is passed on as it is")
    func otherFailuresStayTheirOwn() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("tone.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        try AVAudioFile(forWriting: wav, settings: format.settings).write(from: buffer)
        let engine = ReadingTranscriber(failure: .transcriptionFailed("boom"))
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let error = await #expect(throws: ParolaError.self) {
            try await session.transcribe(source: FileAudioSource(url: wav), options: TranscriptionOptions(model: "openai_whisper-tiny"))
        }
        guard case .transcriptionFailed("boom")? = error else {
            Issue.record("expected the engine's own failure, got \(String(describing: error))")
            return
        }
        #expect(await engine.readURLs.count == 1)
    }
}
