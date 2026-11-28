import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcribing a file macOS can't open", .serialized)
struct TranscriptionSessionConversionTests {
    actor RecordingTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private(set) var readURL: URL?
        private(set) var readFileExisted = false
        private var loaded: String?

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            readURL = url
            readFileExisted = FileManager.default.fileExists(atPath: url.path)
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-convert-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Answers `-version`, and otherwise copies its input to the output it was given, as a working ffmpeg would.
    private func fakeFFmpeg(in dir: URL) throws -> URL {
        let tool = dir.appendingPathComponent("ffmpeg")
        try """
            #!/bin/sh
            [ "$1" = "-version" ] && exit 0
            while [ $# -gt 1 ]; do
              [ "$1" = "-i" ] && input="$2"
              shift
            done
            cp "$input" "$1"
            """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return tool
    }

    private func session(in dir: URL, engine: RecordingTranscriber, ffmpeg: URL?) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(
            modelStore: store, registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { ffmpeg?.path }
        )
    }

    @Test("an .mkv runs on an ffmpeg copy, keeps its own name as the source, and the copy is gone after")
    func convertedThroughFFmpeg() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("clip.mkv")
        try Data("RIFFstub".utf8).write(to: clip)
        let engine = RecordingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: try fakeFFmpeg(in: dir))

        let transcript = try await session.transcribe(
            source: FileAudioSource(url: clip), options: TranscriptionOptions(model: "openai_whisper-tiny")
        )

        let read = try #require(await engine.readURL)
        #expect(read.pathExtension == "m4a")
        #expect(await engine.readFileExisted)
        #expect(!FileManager.default.fileExists(atPath: read.path))
        #expect(transcript.sourceURL == clip)
        #expect(try Data(contentsOf: clip) == Data("RIFFstub".utf8))
    }

    @Test("with no ffmpeg, an .mkv fails with the way forward and the engine never runs")
    func noFFmpegSaysHowToProceed() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("clip.webm")
        try Data("RIFFstub".utf8).write(to: clip)
        let engine = RecordingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let error = await #expect(throws: ParolaError.self) {
            try await session.transcribe(source: FileAudioSource(url: clip), options: TranscriptionOptions(model: "openai_whisper-tiny"))
        }
        guard case .unreadableFile(let name, let reason)? = error else {
            Issue.record("expected unreadableFile, got \(String(describing: error))")
            return
        }
        #expect(name == "clip.webm")
        #expect(reason == FixedFailureText.fileNeedsFFmpeg)
        #expect(await engine.readURL == nil)
    }
}
