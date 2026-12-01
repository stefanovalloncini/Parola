import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcribing the audio track a player plays", .serialized)
struct TranscriptionSessionAudioTrackTests {
    actor ListeningTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private(set) var readURL: URL?
        private(set) var heard: MultiTrackFixtures.Heard?
        private var loaded: String?

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            readURL = url
            heard = try MultiTrackFixtures.heard(in: url)
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private typealias Track = MultiTrackFixtures.Track

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-tracks-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func session(in dir: URL, engine: ListeningTranscriber) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(modelStore: store, registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { nil })
    }

    private func transcribe(_ file: URL, in dir: URL) async throws -> (heard: MultiTrackFixtures.Heard?, read: URL?, transcript: Transcript) {
        let engine = ListeningTranscriber()
        let session = try await session(in: dir, engine: engine)
        let transcript = try await session.transcribe(
            source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny")
        )
        return (await engine.heard, await engine.readURL, transcript)
    }

    @Test("a silent first track with the voice on the second is transcribed from the voice")
    func silentFirstTrack() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "screen.mov", in: dir, tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high)]
        )

        let run = try await transcribe(file, in: dir)

        #expect(run.heard == MultiTrackFixtures.Heard(low: false, high: true))
        #expect(run.transcript.sourceURL == file)
        let read = try #require(run.read)
        #expect(!FileManager.default.fileExists(atPath: read.path))
    }

    @Test("a disabled first track is left out and the enabled one is read")
    func disabledFirstTrack() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "commentary.mov", in: dir,
            tracks: [Track(tone: MultiTrackFixtures.low, enabled: false), Track(tone: MultiTrackFixtures.high)]
        )

        #expect(try await transcribe(file, in: dir).heard == MultiTrackFixtures.Heard(low: false, high: true))
    }

    @Test("two enabled tracks are read mixed, as a player plays them")
    func enabledTracksMix() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "both.mov", in: dir, tracks: [Track(tone: MultiTrackFixtures.low), Track(tone: MultiTrackFixtures.high)]
        )

        #expect(try await transcribe(file, in: dir).heard == MultiTrackFixtures.Heard(low: true, high: true))
    }

    @Test("of two alternates the default one is read, as it is today")
    func alternateDefault() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "languages.mov", in: dir,
            tracks: [Track(tone: MultiTrackFixtures.low), Track(tone: MultiTrackFixtures.high, enabled: false)], alternates: true
        )

        let run = try await transcribe(file, in: dir)

        #expect(run.heard == MultiTrackFixtures.Heard(low: true, high: false))
        #expect(run.read == file)
    }

    @Test("a silent default alternate gives way to the alternate with sound")
    func silentAlternateFallsBack() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "dubbed.mov", in: dir,
            tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false)], alternates: true
        )

        #expect(try await transcribe(file, in: dir).heard == MultiTrackFixtures.Heard(low: false, high: true))
    }

    @Test("a disabled track outside any group is never taken, even when the enabled one is silent")
    func disabledTrackStaysOut() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.movie(
            "quiet.mov", in: dir,
            tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false)]
        )

        let run = try await transcribe(file, in: dir)

        #expect(run.heard == .silence)
        #expect(run.read == file)
    }

    @Test("a file with one ordinary track is handed to the engine as it is")
    func ordinaryFileAsItIs() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try MultiTrackFixtures.ordinary("memo.m4a", in: dir, tone: MultiTrackFixtures.low)

        let run = try await transcribe(file, in: dir)

        #expect(run.read == file)
        #expect(run.heard == MultiTrackFixtures.Heard(low: true, high: false))
    }

    @Test("a video with no audio track fails with its own message and the engine never runs")
    func videoWithoutSound() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await MultiTrackFixtures.videoWithoutSound("silent-film.mov", in: dir)
        let engine = ListeningTranscriber()
        let session = try await session(in: dir, engine: engine)

        let error = await #expect(throws: ParolaError.self) {
            try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny"))
        }
        guard case .unreadableFile(let name, let reason)? = error else {
            Issue.record("expected unreadableFile, got \(String(describing: error))")
            return
        }
        #expect(name == "silent-film.mov")
        #expect(reason == FixedFailureText.fileHasNoAudioTrack)
        #expect(error?.errorDescription == "This file has no audio track.")
        #expect(await engine.readURL == nil)
    }
}

@Suite("Playing the audio track that was transcribed", .serialized)
struct PlayedTrackCopyTests {
    private typealias Track = MultiTrackFixtures.Track

    private func entry(_ name: String, tracks: [Track], alternates: Bool, in dir: URL) async throws -> URL {
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        return try await MultiTrackFixtures.movie(name, in: bundle, tracks: tracks, alternates: alternates)
    }

    private func copies(in dir: URL) -> PlaybackCopies {
        PlaybackCopies(ffmpegPath: { nil }, temporaryFolder: dir.appendingPathComponent("temporary", isDirectory: true))
    }

    @Test("a silent default alternate plays the alternate with sound, from a copy kept in the entry")
    func silentAlternatePlaysTheVoice() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-played-track-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = try await entry(
            "video.mov", tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high, enabled: false)], alternates: true, in: dir
        )

        let copy = try #require(await copies(in: dir).audio(for: media))

        #expect(copy.deletingLastPathComponent() == media.deletingLastPathComponent())
        #expect(try MultiTrackFixtures.heard(in: copy) == MultiTrackFixtures.Heard(low: false, high: true))
    }

    @Test("enabled tracks a player already mixes need no copy")
    func mixedTracksPlayAsTheyAre() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-played-track-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = try await entry(
            "video.mov", tracks: [Track(tone: nil), Track(tone: MultiTrackFixtures.high)], alternates: false, in: dir
        )

        #expect(await copies(in: dir).audio(for: media) == nil)
    }
}
