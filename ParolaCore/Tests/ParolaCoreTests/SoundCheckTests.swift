import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

@Suite("Files whose sound an engine would miss", .serialized)
struct SoundCheckTests {
    /// Hears the first channel alone, as Apple Speech does with a file, and keeps how loud each half was.
    private actor FirstChannelEngine: Transcriber {
        static let engineID = EngineID.appleSpeech
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private(set) var halves: [Float] = []
        private(set) var seconds = 0.0
        private(set) var peak: Float = 0
        private(set) var readURL: URL?

        func load(model: String) async throws {}
        func unload() async {}
        func loadedModelName() async -> String? { "test" }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            readURL = url
            let file = try AVAudioFile(forReading: url)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
            let half = samples.count / 2
            halves = [samples[..<half], samples[half...]].map { part in (part.reduce(0) { $0 + $1 * $1 } / Float(max(part.count, 1))).squareRoot() }
            peak = samples.map(abs).max() ?? 0
            seconds = Double(samples.count) / file.processingFormat.sampleRate
            return Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")], language: "en", modelName: "test", sourceURL: url)
        }
    }

    private static let rate = 48_000.0

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sound-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// `level` gives each channel's sample factor at a time in seconds; the sound is a 300 Hz tone.
    private func write(
        _ name: String, in folder: URL, seconds: Double, channels: AVAudioChannelCount, format id: AudioFormatID = kAudioFormatLinearPCM,
        float: Bool = false, level: (Int, Double) -> Float
    ) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var settings: [String: Any] = [AVFormatIDKey: id, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: channels]
        if id == kAudioFormatLinearPCM {
            settings[AVLinearPCMBitDepthKey] = float ? 32 : 16
            settings[AVLinearPCMIsFloatKey] = float
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(seconds * Self.rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try #require(buffer.floatChannelData)
        for frame in 0..<frames {
            let time = Double(frame) / Self.rate
            let tone = Float(sin(2 * .pi * 300 * time))
            for channel in 0..<Int(channels) { data[channel][frame] = tone * level(channel, time) }
        }
        try file.write(from: buffer)
        return url
    }

    private func run(_ file: URL, on engine: FirstChannelEngine, in folder: URL, ffmpeg: String? = nil) async throws -> Transcript {
        let registry = EngineRegistry()
        await registry.register(engineID: .appleSpeech, capabilities: .whisperKitDefaults) { _ in engine }
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder), registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { ffmpeg }
        )
        return try await session.transcribe(source: FileAudioSource(url: file), options: TranscriptionOptions(model: "apple-speech-analyzer", language: "en"))
    }

    @Test("an interview with a microphone on each side reaches a one-channel engine whole")
    func bothSidesAreHeard() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try write("interview.wav", in: folder, seconds: 6, channels: 2) { channel, time in (channel == 0) == (time < 3) ? 0.5 : 0 }
        let engine = FirstChannelEngine()

        let transcript = try await run(file, on: engine, in: folder)

        let halves = await engine.halves
        #expect(halves.allSatisfy { $0 > 0.1 }, "each side is in the copy: \(halves)")
        #expect(abs(await engine.seconds - 6) < 0.1)
        #expect(transcript.sourceURL == file)
        #expect(transcript.skippedAudio == nil)
        let copy = try #require(await engine.readURL)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test("two sides with opposite signs, silent once mixed, are read from one of them")
    func oppositeSides() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try write("inverted.wav", in: folder, seconds: 6, channels: 2) { channel, _ in channel == 0 ? 0.4 : -0.5 }
        #expect(SoundCheck.look(at: file, hearsOneChannel: false).mix == .channel(1, gain: 1))
        let engine = FirstChannelEngine()

        _ = try await run(file, on: engine, in: folder)

        #expect(await engine.halves.allSatisfy { $0 > 0.2 })
        let alone = try write("one-of-six.wav", in: folder, seconds: 6, channels: 2) { channel, _ in channel == 0 ? 0.5 : 0 }
        #expect(SoundCheck.look(at: alone, hearsOneChannel: false) == SoundCheck.Finding())
    }

    @Test("a float recording far above full scale is brought down to it")
    func tooLoud() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try write("loud.wav", in: folder, seconds: 4, channels: 1, float: true) { _, _ in 8 }
        let engine = FirstChannelEngine()

        _ = try await run(file, on: engine, in: folder)

        #expect(await engine.peak > 0.9)
        #expect(await engine.peak <= 1.01)
    }

    @Test("a file that broke off halfway says how much of it is missing")
    func brokenOff() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = try write("whole.flac", in: folder, seconds: 20, channels: 1, format: kAudioFormatFLAC) { _, _ in 0.5 }
        #expect(SoundCheck.look(at: whole, hearsOneChannel: true) == SoundCheck.Finding())
        let data = try Data(contentsOf: whole)
        let cut = folder.appendingPathComponent("cut.flac")
        try data.prefix(data.count / 2).write(to: cut)

        let missing = SoundCheck.look(at: cut, hearsOneChannel: true).missingSeconds

        #expect(missing > 8 && missing < 12, "\(missing)")
    }

    @Test("sound that starts late in a video keeps its place in time")
    func lateStart() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await MultiTrackFixtures.movie("late.mov", in: folder, tracks: [.init(tone: 440, start: 3)], aac: true, video: true)
        let engine = FirstChannelEngine()

        _ = try await run(file, on: engine, in: folder)

        let halves = await engine.halves
        #expect(halves[0] < 0.01 && halves[1] > 0.05, "\(halves)")
        #expect(abs(await engine.seconds - 6) < 0.2)
    }

    @Test("sound that starts late in a file ffmpeg converts keeps its place too", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func lateStartThroughFFmpeg() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ffmpeg = try #require(MediaConversion.ffmpegPath())
        let tone = try MultiTrackFixtures.ordinary("tone.m4a", in: folder, tone: 440)
        let file = folder.appendingPathComponent("late.mkv")
        let made = try await ToolProcess.run(
            ffmpeg, ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "color=s=64x64:r=25:d=6", "-itsoffset", "3", "-i", tone.path, "-c:v", "mpeg4", "-c:a", "copy", file.path],
            environment: ProcessInfo.processInfo.environment, budget: .seconds(20), clock: ContinuousClock()
        )
        #expect(made.ending == .exited(0))
        let engine = FirstChannelEngine()

        _ = try await run(file, on: engine, in: folder, ffmpeg: ffmpeg)

        let halves = await engine.halves
        #expect(halves[0] < 0.01 && halves[1] > 0.05, "\(halves)")
        #expect(abs(await engine.seconds - 6) < 0.2)
    }

    @Test("a WAV whose recorder died before it wrote the length is read whole")
    func unfinishedWAV() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = try write("whole.wav", in: folder, seconds: 4, channels: 1) { _, _ in 0.5 }
        var data = try Data(contentsOf: whole)
        let body = try #require(data.range(of: Data("data".utf8))).upperBound
        data.replaceSubrange(body..<body + 4, with: Data(count: 4))
        data.replaceSubrange(4..<8, with: Data(count: 4))
        let file = folder.appendingPathComponent("died.wav")
        try data.write(to: file)
        let engine = FirstChannelEngine()

        let transcript = try await run(file, on: engine, in: folder)

        #expect(await engine.halves.allSatisfy { $0 > 0.1 })
        #expect(abs((transcript.durationSeconds ?? 0) - 4) < 0.1)
        #expect(try Data(contentsOf: file) == data, "the person's file is left as it is")
    }

    @Test("MP3 files joined into one are read past the first, whose header names its own length alone")
    func joinedMP3() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 128 kbit/s mono frames of silence, 1,152 samples each; the first holds the encoder's header.
        let silent = Data([0xFF, 0xFB, 0x90, 0xC4]) + Data(count: 413)
        func file(frames: Int) -> Data {
            func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
            var header = silent
            header.replaceSubrange(21..<37, with: Data("Info".utf8) + number(3) + number(frames) + number((frames + 1) * silent.count))
            return header + (0..<frames).reduce(into: Data()) { all, _ in all.append(silent) }
        }
        let one = folder.appendingPathComponent("one.mp3"), two = folder.appendingPathComponent("two.mp3")
        try file(frames: 200).write(to: one)
        try (file(frames: 200) + file(frames: 200)).write(to: two)
        #expect(JoinedMP3.shortHeader(in: one) == nil)
        let engine = FirstChannelEngine()

        let transcript = try await run(two, on: engine, in: folder)

        #expect(abs(await engine.seconds - 400 * 1_152 / 44_100) < 0.3)
        #expect(abs((transcript.durationSeconds ?? 0) - 400 * 1_152 / 44_100) < 0.3)
    }
}
