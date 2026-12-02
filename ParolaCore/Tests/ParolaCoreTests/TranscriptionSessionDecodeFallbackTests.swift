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
        #expect(transcript.skippedAudio == nil)
    }

    @Test("with no ffmpeg, the packet macOS refuses is read as silence and the transcript says how much")
    func noFFmpegReadsAroundTheDamage() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try #require(fixture)
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let transcript = try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny"))

        let urls = await engine.readURLs
        #expect(urls.count == 2)
        let copy = try #require(urls.last)
        #expect(copy.pathExtension == "wav")
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(abs(await engine.samplesRead - 49_152) <= 2_048)
        let skipped = try #require(transcript.skippedAudio)
        #expect(skipped.places == 1)
        #expect(skipped.seconds > 0 && skipped.seconds < 0.3)
        #expect(transcript.sourceURL == file)
    }

    @Test("a 16 kHz mono AAC recording with one packet over 1 KB, as some meeting recorders write, reads to its end without ffmpeg")
    func oversizedPacketBuiltHere() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try OversizedPacketAudio.make(in: dir) { index, count in index == count / 2 }
        #expect(DecodeCheck.stopsPartway(file))
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let transcript = try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny"))

        #expect(abs(await engine.samplesRead - 48_000) <= 3_072)
        let skipped = try #require(transcript.skippedAudio)
        #expect(skipped.places == 1)
        #expect(skipped.seconds > 0 && skipped.seconds < 0.3)
    }

    @Test("when no part of the audio decodes, it still fails saying macOS can't decode it and how to fix that")
    func nothingDecodes() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try OversizedPacketAudio.make(in: dir) { _, _ in true }
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: nil)

        let error = await #expect(throws: ParolaError.self) {
            try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "openai_whisper-tiny"))
        }
        guard case .unreadableFile(let name, let reason)? = error else {
            Issue.record("expected unreadableFile, got \(String(describing: error))")
            return
        }
        #expect(name == file.lastPathComponent)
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

/// Three seconds of AAC-LC at 16 kHz mono in ADTS frames, the frames `padded` picks grown with zeros to 1,100 bytes:
/// past the 1 KB Apple's decoder takes, while other decoders read them whole.
enum OversizedPacketAudio {
    static func make(in dir: URL, padded: (_ index: Int, _ count: Int) -> Bool) throws -> URL {
        let url = dir.appendingPathComponent("lecture.aac")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let samples = try #require(buffer.floatChannelData?[0])
        var seed: UInt32 = 1
        for index in 0..<48_000 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(seed >> 8) / Float(1 << 24) - 0.5
            samples[index] = 0.4 * sinf(2 * .pi * 440 * Float(index) / 16_000) + 0.1 * noise
        }
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1]
            try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
        }
        var bytes = [UInt8](try Data(contentsOf: url))
        var frames: [(start: Int, length: Int)] = []
        var offset = 0
        while offset + 7 <= bytes.count, bytes[offset] == 0xFF, bytes[offset + 1] & 0xF6 == 0xF0 {
            let length = Int(bytes[offset + 3] & 0x3) << 11 | Int(bytes[offset + 4]) << 3 | Int(bytes[offset + 5]) >> 5
            frames.append((offset, length))
            offset += length
        }
        try #require(frames.count > 10)
        let grown = 1_100
        for (index, frame) in frames.enumerated().reversed() where padded(index, frames.count) {
            bytes.insert(contentsOf: [UInt8](repeating: 0, count: grown - frame.length), at: frame.start + frame.length)
            bytes[frame.start + 3] = bytes[frame.start + 3] & 0xFC | UInt8(grown >> 11 & 0x3)
            bytes[frame.start + 4] = UInt8(grown >> 3 & 0xFF)
            bytes[frame.start + 5] = bytes[frame.start + 5] & 0x1F | UInt8((grown & 0x7) << 5)
        }
        try Data(bytes).write(to: url)
        return url
    }
}
