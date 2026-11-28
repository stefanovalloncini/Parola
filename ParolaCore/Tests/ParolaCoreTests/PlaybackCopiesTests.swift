import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

@Suite("A copy to play for a file macOS stops decoding partway", .serialized)
struct PlaybackCopiesTests {
    private let audioFixture = Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "m4a")
    private let videoFixture = Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "mp4")
    private let webmFixture = Bundle.module.url(forResource: "tiny", withExtension: "webm")

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func note() { lock.withLock { count += 1 } }
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-playback-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The fixture as an entry holds it: `audio.<ext>` inside a `.parola` folder.
    private func entry(holding fixture: URL?, in dir: URL) throws -> URL {
        let bundle = dir.appendingPathComponent("entry.parola", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let source = try #require(fixture)
        let audio = bundle.appendingPathComponent("audio.\(source.pathExtension)")
        try FileManager.default.copyItem(at: source, to: audio)
        return audio
    }

    private func copies(in dir: URL, ffmpeg: String?, calls: Calls = Calls()) -> PlaybackCopies {
        PlaybackCopies(
            ffmpegPath: { calls.note(); return ffmpeg },
            temporaryFolder: dir.appendingPathComponent("temporary", isDirectory: true)
        )
    }

    private func tone(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("tone.m4a")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1]
        try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
        return url
    }

    @Test("Apple's decoder takes up to 1 KB per channel in a packet")
    func packetLimitScalesWithChannels() {
        #expect(!PlaybackCopy.outgrowsDecoder(maximumPacketBytes: 1024, channels: 1))
        #expect(PlaybackCopy.outgrowsDecoder(maximumPacketBytes: 1100, channels: 1))
        #expect(!PlaybackCopy.outgrowsDecoder(maximumPacketBytes: 1600, channels: 2))
        #expect(PlaybackCopy.outgrowsDecoder(maximumPacketBytes: 2100, channels: 2))
    }

    @Test("the fixtures' 1,100-byte packet is found without decoding, and an ordinary AAC file has none")
    func undecodablePacketsAreFound() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(PlaybackCopy.channelsIfUndecodable(try #require(audioFixture)) == 1)
        #expect(PlaybackCopy.channelsIfUndecodable(try #require(videoFixture)) == 1)
        #expect(PlaybackCopy.channelsIfUndecodable(try tone(in: dir)) == nil)
    }

    @Test("an entry keeps its copy beside its media, a loose file's goes to the temporary folder, and new media gets a new name")
    func copiesLiveWithTheirMedia() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let temporary = dir.appendingPathComponent("temporary")
        let audio = try entry(holding: audioFixture, in: dir)
        let inEntry = try #require(PlaybackCopy.destination(for: audio, temporaryFolder: temporary))
        #expect(inEntry.deletingLastPathComponent() == audio.deletingLastPathComponent())
        #expect(inEntry.lastPathComponent.hasPrefix("playback-"))

        let fixture = try #require(audioFixture)
        let loose = try #require(PlaybackCopy.destination(for: fixture, temporaryFolder: temporary))
        #expect(loose.deletingLastPathComponent().path == temporary.path)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: audio.path)
        #expect(PlaybackCopy.destination(for: audio, temporaryFolder: temporary) != inEntry)
    }

    @Test("an entry's copy is made once, plays to the end, and a second ask finds it", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func copyIsMadeOnceAndDecodes() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try entry(holding: audioFixture, in: dir)
        let calls = Calls()
        let store = copies(in: dir, ffmpeg: MediaConversion.ffmpegPath(), calls: calls)

        async let first = store.audio(for: audio)
        async let second = store.audio(for: audio)
        let made = try #require(await first)
        #expect(await second == made)
        #expect(calls.value == 1)

        let bundle = audio.deletingLastPathComponent()
        #expect(made.deletingLastPathComponent().path == bundle.path)
        #expect(ParolaDocument.audioURL(in: bundle, manifest: .init(originalAudioName: "", modelName: "", language: ""))?.lastPathComponent == "audio.m4a")
        #expect(!DecodeCheck.stopsPartway(made))
        let played = try AVAudioFile(forReading: made)
        let original = try AVAudioFile(forReading: audio)
        #expect(abs(Double(played.length) / played.fileFormat.sampleRate - Double(original.length) / original.fileFormat.sampleRate) < 0.05)

        #expect(await store.audio(for: audio) == made)
        #expect(calls.value == 1)
    }

    @Test("a copy of replaced media takes the old copy's place", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func replacedMediaRetiresTheOldCopy() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try entry(holding: audioFixture, in: dir)
        let store = copies(in: dir, ffmpeg: MediaConversion.ffmpegPath())
        let old = try #require(await store.audio(for: audio))

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: audio.path)
        let new = try #require(await store.audio(for: audio))

        #expect(new != old)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test("a file that decodes to the end, or no ffmpeg, plays as it is and leaves the entry alone")
    func noCopyWhenNoneIsNeededOrPossible() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        #expect(await copies(in: dir, ffmpeg: MediaConversion.ffmpegPath(), calls: calls).audio(for: try tone(in: dir)) == nil)
        #expect(calls.value == 0)

        let audio = try entry(holding: audioFixture, in: dir)
        #expect(await copies(in: dir, ffmpeg: nil).audio(for: audio) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: audio.deletingLastPathComponent().path) == ["audio.m4a"])
    }

    @Test("a video plays its own picture over the copy's sound", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func videoKeepsItsPicture() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = try entry(holding: videoFixture, in: dir)
        let copy = try #require(await copies(in: dir, ffmpeg: MediaConversion.ffmpegPath()).audio(for: video))

        let composition = try #require(await PlaybackCopy.playerAsset(media: video, audio: copy) as? AVComposition)
        let pictures = try await composition.loadTracks(withMediaType: .video)
        let sounds = try await composition.loadTracks(withMediaType: .audio)
        #expect(pictures.count == 1)
        #expect(sounds.count == 1)
        #expect(pictures.first?.segments.first?.sourceURL?.path == video.path)
        #expect(sounds.first?.segments.first?.sourceURL?.path == copy.path)

        let alone = try #require(await PlaybackCopy.playerAsset(media: copy, audio: copy) as? AVURLAsset)
        #expect(alone.url.path == copy.path)
    }

    @Test("a file macOS can't open gets a copy, and an ordinary one doesn't")
    func unopenableFilesNeedACopy() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(PlaybackCopy.channelsNeedingCopy(try #require(webmFixture)) == 2)
        #expect(PlaybackCopy.channelsNeedingCopy(try #require(audioFixture)) == 1)
        #expect(PlaybackCopy.channelsNeedingCopy(try tone(in: dir)) == nil)
    }

    @Test("a .webm entry plays its copy's sound alone", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func webmPlaysItsCopy() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let webm = try entry(holding: webmFixture, in: dir)
        let copy = try #require(await copies(in: dir, ffmpeg: MediaConversion.ffmpegPath()).audio(for: webm))

        #expect(copy.deletingLastPathComponent().path == webm.deletingLastPathComponent().path)
        #expect(!DecodeCheck.stopsPartway(copy))
        let asset = try #require(await PlaybackCopy.playerAsset(media: webm, audio: copy) as? AVURLAsset)
        #expect(asset.url.path == copy.path)
    }

    @Test("a burn with the copy's sound plays to the end, and one with the video's own keeps its packets", .enabled(if: MediaConversion.ffmpegPath() != nil))
    func burnTakesTheCopysSound() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = try entry(holding: videoFixture, in: dir)
        let copy = try #require(await copies(in: dir, ffmpeg: MediaConversion.ffmpegPath()).audio(for: video))
        let cue = Transcript(segments: [TranscriptSegment(id: 0, start: 0.5, end: 1.5, text: "CAPTION")], language: "en", modelName: "test")

        let withCopy = dir.appendingPathComponent("with-copy.mp4")
        try await SubtitleBurner.burn(transcript: cue, video: video, sound: copy, to: withCopy)
        #expect(!DecodeCheck.stopsPartway(withCopy))
        #expect(try await AVURLAsset(url: withCopy).loadTracks(withMediaType: .video).count == 1)

        let asItIs = dir.appendingPathComponent("as-it-is.mp4")
        try await SubtitleBurner.burn(transcript: cue, video: video, to: asItIs)
        #expect(DecodeCheck.stopsPartway(asItIs))
    }
}
