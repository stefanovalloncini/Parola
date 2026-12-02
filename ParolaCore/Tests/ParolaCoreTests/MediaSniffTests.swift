import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

@Suite("Telling media by its content")
struct MediaSniffTests {
    private static func bytes(_ parts: Any...) -> [UInt8] {
        var out: [UInt8] = []
        for part in parts {
            switch part {
            case let text as String: out += Array(text.utf8)
            case let raw as [UInt8]: out += raw
            case let raw as [Int]: out += raw.map { UInt8($0) }
            case let count as Int: out += [UInt8](repeating: 0, count: count)
            default: preconditionFailure("unexpected header part")
            }
        }
        return out
    }

    private static func transportStream(packet: Int, lead: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: packet * 3 + lead)
        for index in 0..<3 { out[lead + index * packet] = 0x47 }
        return out
    }

    struct Header: Sendable, CustomTestStringConvertible {
        let name: String
        let bytes: [UInt8]
        let expected: String?

        init(_ name: String, _ bytes: [UInt8], _ expected: String?) {
            self.name = name
            self.bytes = bytes
            self.expected = expected
        }

        var testDescription: String { name }
    }

    static let headers: [Header] = [
        Header("WAVE", bytes("RIFF", [0x24, 0, 0, 0], "WAVEfmt "), "wav"),
        Header("AVI", bytes("RIFF", [0x24, 0, 0, 0], "AVI LIST"), "avi"),
        Header("AIFF", bytes("FORM", 4, "AIFFCOMM"), "aiff"),
        Header("AIFC", bytes("FORM", 4, "AIFCFVER"), "aifc"),
        Header("CAF", bytes("caff", [0, 1, 0, 0]), "caf"),
        Header("FLAC", bytes("fLaC", [0, 0, 0, 0x22]), "flac"),
        Header("Ogg", bytes("OggS", [0, 2], 20), "ogg"),
        Header("AMR", bytes("#!AMR\n", 8), "amr"),
        Header("MPEG-4 audio", bytes([0, 0, 0, 0x20], "ftypM4A ", 8), "m4a"),
        Header("MPEG-4 video", bytes([0, 0, 0, 0x20], "ftypisom", 8), "mp4"),
        Header("QuickTime", bytes([0, 0, 0, 0x14], "ftypqt  ", 8), "mov"),
        Header("QuickTime without a type box", bytes([0, 0, 0, 8], "wide", [0, 0, 0, 8], "mdat"), "mov"),
        Header("MP3 behind a tag", bytes("ID3", [3, 0, 0, 0, 0, 0, 4], 4, [0xFF, 0xFB, 0x90, 0x64]), "mp3"),
        Header("ADTS behind a tag", bytes("ID3", [3, 0, 0, 0, 0, 0, 4], 4, [0xFF, 0xF1, 0x50, 0x80]), "aac"),
        Header("MP3 frame", bytes([0xFF, 0xFB, 0x90, 0x64], 16), "mp3"),
        Header("ADTS frame", bytes([0xFF, 0xF1, 0x50, 0x80], 16), "aac"),
        Header("Matroska", bytes([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82, 0x88], "matroska"), "mkv"),
        Header("WebM", bytes([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82, 0x84], "webm"), "webm"),
        Header("ASF", bytes([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C]), "wmv"),
        Header("MPEG program stream", bytes([0, 0, 1, 0xBA], 12), "mpg"),
        Header("transport stream", transportStream(packet: 188, lead: 0), "m2ts"),
        Header("timestamped transport stream", transportStream(packet: 192, lead: 4), "m2ts"),
        Header("plain text", bytes("Hello, this is a note.\n"), nil),
        Header("TypeScript", bytes("export const greeting = 'hi'\n"), nil),
        Header("PDF", bytes("%PDF-1.7\n"), nil),
        Header("JPEG", bytes([0xFF, 0xD8, 0xFF, 0xE0], 16), nil),
        Header("MPEG-2 ADTS frame", bytes([0xFF, 0xF9, 0x50, 0x80], 16), "aac"),
        Header("a reserved MPEG layer", bytes([0xFF, 0xE1, 0x90, 0x64], 16), nil),
        Header("a reserved MPEG sample rate", bytes([0xFF, 0xFB, 0x9C, 0x64], 16), nil),
        Header("nothing", [], nil),
    ]

    @Test("a header names the kind it starts", arguments: headers)
    func header(_ header: Header) {
        #expect(MediaSniff.fileExtension(ofHeader: header.bytes) == header.expected)
    }

    @Test("every kind it can name is one intake takes")
    func namedKindsAreMedia() {
        let named = Set(Self.headers.compactMap(\.expected))
        for ext in named {
            #expect(MediaFileKind(name: "clip.\(ext)") == .media, "\(ext)")
        }
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sniff-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func file(_ name: String, _ header: [UInt8], in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(header + [UInt8](repeating: 0, count: 64)).write(to: url)
        return url
    }

    @Test("a missing or wrong name takes the content's extension; a name that fits, or one intake refuses on purpose, stays")
    func corrections() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wave = Self.bytes("RIFF", [0x24, 0, 0, 0], "WAVEfmt ")
        let isoAudio = Self.bytes([0, 0, 0, 0x20], "ftypM4A ", 8)
        let isoVideo = Self.bytes([0, 0, 0, 0x20], "ftypisom", 8)
        let asf: [UInt8] = [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C]

        #expect(MediaSniff.correctedExtension(for: try file("recording", wave, in: dir)) == "wav")
        #expect(MediaSniff.correctedExtension(for: try file("voice.dat", isoAudio, in: dir)) == "m4a")
        #expect(MediaSniff.correctedExtension(for: try file("song.mp3", isoAudio, in: dir)) == "m4a")
        #expect(MediaSniff.correctedExtension(for: try file("talk.m4v", isoVideo, in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("talk.MOV", isoVideo, in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("music.wma", asf, in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("renamed.wma", isoAudio, in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("album.mka", Self.bytes([0x1A, 0x45, 0xDF, 0xA3], 8, "matroska"), in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("broadcast.ts", Self.transportStream(packet: 188, lead: 0), in: dir)) == "m2ts")
        #expect(MediaSniff.correctedExtension(for: try file("app.ts", Self.bytes("export const a = 1\n"), in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: try file("notes", Self.bytes("hello\n"), in: dir)) == nil)
        #expect(MediaSniff.correctedExtension(for: dir.appendingPathComponent("missing")) == nil)
        #expect(MediaSniff.correctedExtension(for: dir) == nil)
        let pipe = dir.appendingPathComponent("stream")
        try #require(mkfifo(pipe.path, 0o644) == 0)
        #expect(MediaSniff.correctedExtension(for: pipe) == nil)
    }

    @Test("a .parola bundle keeps a nameless recording's audio under the extension its content calls for")
    func documentStoresContentExtension() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memo = try MisnamedAudio.aac(named: "memo", in: dir)
        let transcript = Transcript(segments: [], language: "en", modelName: "m", sourceURL: memo, durationSeconds: 1)

        let bundle = try ParolaDocument.write(transcript: transcript, audioURL: memo, to: dir.appendingPathComponent("entry"))

        let loaded = try ParolaDocument.read(at: bundle)
        #expect(loaded.manifest.audioFilename == "audio.m4a")
        #expect(loaded.manifest.originalAudioName == "memo")
    }
}

enum MisnamedAudio {
    /// One second of a 440 Hz tone at 16 kHz, encoded as AAC in an MPEG-4 file and then given `name`.
    static func aac(named name: String, in dir: URL) throws -> URL {
        let made = dir.appendingPathComponent(UUID().uuidString + ".m4a")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<16_000 { samples[index] = 0.5 * sinf(2 * .pi * 440 * Float(index) / 16_000) }
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1]
            let file = try AVAudioFile(forWriting: made, settings: settings)
            try file.write(from: buffer)
        }
        let named = dir.appendingPathComponent(name)
        try FileManager.default.moveItem(at: made, to: named)
        return named
    }
}

@Suite("Transcribing a file whose name doesn't say what it holds", .serialized)
struct TranscriptionSessionContentNameTests {
    actor ReadingTranscriber: Transcriber {
        static let engineID = EngineID.whisperKit
        static let capabilities = EngineCapabilities.whisperKitDefaults

        private(set) var readURL: URL?
        private(set) var samplesRead = 0
        private var loaded: String?

        func load(model: String) async throws { loaded = model }
        func unload() async { loaded = nil }
        func loadedModelName() async -> String? { loaded }

        func transcribe(url: URL, options: TranscriptionOptions, handlers: TranscribeHandlers) async throws -> Transcript {
            readURL = url
            samplesRead = (try? await WhisperKitTranscriber.loadSamples(url: url, channelMode: .sumChannels(nil), deadline: .seconds(30)))?.count ?? 0
            return Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "ok")],
                language: "en", modelName: loaded ?? "?", sourceURL: url, durationSeconds: 1
            )
        }
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-content-name-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Answers `-version`, and otherwise copies its input to the output it was given.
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

    private func session(in dir: URL, engine: ReadingTranscriber, ffmpeg: URL? = nil) async throws -> TranscriptionSession {
        let registry = EngineRegistry()
        await registry.register(engineID: .whisperKit, capabilities: .whisperKitDefaults) { _ in engine }
        let store = ModelStore(modelsDirectory: dir)
        try store.seedInstalledModel("openai_whisper-tiny")
        return TranscriptionSession(
            modelStore: store, registry: registry, fileReadClock: ContinuousClock(), ffmpegPath: { ffmpeg?.path }
        )
    }

    @Test("an MPEG-4 file named .mp3 is read whole as what it is, under its own name, and the stand-in is gone after")
    func wrongExtension() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = try MisnamedAudio.aac(named: "song.mp3", in: dir)
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine)

        let transcript = try await session.transcribe(source: FileAudioSource(url: song), options: TranscriptionOptions(model: "openai_whisper-tiny"))

        let read = try #require(await engine.readURL)
        #expect(read.pathExtension == "m4a")
        #expect(!FileManager.default.fileExists(atPath: read.deletingLastPathComponent().path))
        let samples = await engine.samplesRead
        #expect(abs(samples - 16_000) <= 2_048, "read \(samples) samples")
        #expect(transcript.sourceURL == song)
        #expect(FileManager.default.fileExists(atPath: song.path))
    }

    @Test("a Matroska file with no extension goes through ffmpeg like one named .mkv")
    func missingExtensionConverts() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("clip")
        try Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82, 0x88] + Array("matroska".utf8) + [UInt8](repeating: 0, count: 64)).write(to: clip)
        let engine = ReadingTranscriber()
        let session = try await session(in: dir, engine: engine, ffmpeg: try fakeFFmpeg(in: dir))

        let transcript = try await session.transcribe(source: FileAudioSource(url: clip), options: TranscriptionOptions(model: "openai_whisper-tiny"))

        let read = try #require(await engine.readURL)
        #expect(read.pathExtension == "m4a")
        #expect(read.lastPathComponent.hasPrefix("clip"))
        #expect(transcript.sourceURL == clip)
    }
}
