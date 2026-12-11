import AVFoundation
import Foundation
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Reading a video for a trim")
struct VideoTrimCheckTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-video-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func transcript(seconds: Double) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0.2, end: max(0.3, seconds - 0.2), text: "ciao")],
            language: "it", modelName: "m", durationSeconds: seconds
        )
    }

    private func movie(_ name: String, _ spec: TestVideo.Spec) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        try await TestVideo.write(spec, to: url)
        return url
    }

    private func check(_ url: URL, seconds: Double) async throws -> AudioTrim.Source {
        try await AudioTrim.check(media: url, transcript: Self.transcript(seconds: seconds), duration: seconds)
    }

    @Test("an H.264 .mp4 and an HEVC .mov are taken, with their frames, transform and sound rate")
    func takesH264AndHEVC() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var turned = TestVideo.Spec(seconds: 3)
        turned.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        let h264 = try await check(try await movie("talk.mp4", turned), seconds: 3)
        let video = try #require(h264.video)
        #expect(video.codec == .h264)
        #expect(video.fileType == .mp4)
        #expect(video.frames.count == 90)
        #expect(video.frames.stored == 90)
        #expect(video.frames.starts.first == 0)
        #expect(video.frames.seconds(video.frames.end) == 3)
        #expect(video.transform == turned.transform)
        #expect(video.width == 320 && video.height == 180)

        var spec = TestVideo.Spec(seconds: 2)
        spec.codec = .hevc
        let hevc = try await check(try await movie("phone.mov", spec), seconds: 2)
        #expect(hevc.video?.codec == .hevc)
        #expect(hevc.video?.fileType == .mov)
    }

    @Test("10-bit HLG HEVC is taken as 10-bit, with its colour tags")
    func takesTenBitHLG() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.codec = .hevc10HLG
        let source = try await check(try await movie("hdr.mov", spec), seconds: 1)
        let video = try #require(source.video)
        #expect(video.codec == .hevc10)
        #expect(video.colour?.transfer == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(video.colour?.primaries == AVVideoColorPrimaries_ITU_R_2020)
    }

    @Test("a timecode track's first frame is read in a .mov")
    func readsTheTimecode() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.timecodeStart = 108_000
        let source = try await check(try await movie("camera.mov", spec), seconds: 1)
        let timecode = try #require(source.video?.timecode)
        #expect(timecode.start == 108_000)
        #expect(timecode.quanta == 30)
    }

    @Test("ProRes is refused for its codec")
    func refusesProRes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.codec = .proRes
        let url = try await movie("master.mov", spec)
        await #expect(throws: TrimRefusal.videoCodec) { _ = try await check(url, seconds: 1) }
    }

    @Test("a .3gp is refused for its kind of file")
    func refusesOtherContainers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await movie("phone.3gp", TestVideo.Spec(seconds: 1))
        await #expect(throws: TrimRefusal.videoContainer) { _ = try await check(url, seconds: 1) }
    }

    @Test("two picture tracks are refused")
    func refusesTwoPictures() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.secondVideoTrack = true
        let url = try await movie("two.mov", spec)
        await #expect(throws: TrimRefusal.severalVideoTracks) { _ = try await check(url, seconds: 1) }
    }

    @Test("a caption track is refused")
    func refusesCaptions() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.closedCaptions = true
        let url = try await movie("captioned.mov", spec)
        await #expect(throws: TrimRefusal.textTracks) { _ = try await check(url, seconds: 1) }
    }

    @Test("a picture with transparency is refused")
    func refusesAlpha() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.codec = .hevcWithAlpha
        let url = try await movie("overlay.mov", spec)
        await #expect(throws: TrimRefusal.transparency) { _ = try await check(url, seconds: 1) }
    }

    @Test("sound that starts half a second after the picture is refused")
    func refusesLateSound() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 2)
        spec.soundStart = 0.5
        let url = try await movie("late.mov", spec)
        await #expect(throws: TrimRefusal.soundStartsLate) { _ = try await check(url, seconds: 2) }
    }

    @Test("the rules in order: kind of file, protection, readability, tracks, transparency, codec, then the sound")
    func rules() {
        let fine = VideoTrim.Facts(fileExtension: "mp4", codec: .h264)
        #expect(VideoTrim.refusal(fine) == nil)
        var other = fine
        other.fileExtension = "mkv"
        other.isProtected = true
        #expect(VideoTrim.refusal(other) == .videoContainer)
        var locked = fine
        locked.isProtected = true
        locked.codec = nil
        #expect(VideoTrim.refusal(locked) == .protectedMedia)
        var unreadable = fine
        unreadable.isReadable = false
        #expect(VideoTrim.refusal(unreadable) == .unreadable)
        var chapters = fine
        chapters.textTracks = 1
        #expect(VideoTrim.refusal(chapters) == .textTracks)
        var codec = fine
        codec.codec = nil
        #expect(VideoTrim.refusal(codec) == .videoCodec)
        var pieces = fine
        pieces.soundEdits = 2
        #expect(VideoTrim.refusal(pieces) == .soundStartsLate)
        var withinAFrame = fine
        withinAFrame.soundStart = 0.03
        #expect(VideoTrim.refusal(withinAFrame) == nil)
        withinAFrame.soundStart = 0.04
        #expect(VideoTrim.refusal(withinAFrame) == .soundStartsLate)
    }

    @Test("the sound's bit rate comes from its own track, not from the size of a file that holds a picture too")
    func soundRateOfAMovie() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 3)
        spec.noise = true
        let url = try await movie("talk.mp4", spec)
        let source = try await check(url, seconds: 3)
        let video = try #require(source.video)
        let offered = AudioTrim.aacBitRates(rate: 48_000, channels: 2)
        let fromTrack = AudioTrim.nearestBitRate(to: video.soundBitRate, offered: offered)
        let bytes = try #require(AudioTrim.AudioStamp(of: url)).bytes
        let fromSize = AudioTrim.nearestBitRate(to: Int(Double(bytes) * 8 / 3), offered: offered)
        #expect(fromTrack != fromSize)
        #expect(source.output == .aac(bitRate: try #require(fromTrack)))
        let estimate = source.bytes(keeping: 1.5)
        #expect(estimate >= Int64(Double(video.bitRate + (fromTrack ?? 0)) / 8 * 1.5) + 65_536)
    }

    @Test("a movie whose sound stops decoding partway is refused as unreadable")
    func unreadableSound() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "mp4"))
        await #expect(throws: TrimRefusal.unreadable) {
            _ = try await AudioTrim.check(media: fixture, transcript: Self.transcript(seconds: 3), duration: nil)
        }
    }
}

@Suite("Snapping cuts to frames")
struct VideoFramesSnapTests {
    @Test("at 30 frames a second a bound moves to the nearest frame start, a tie to the later one; 0 stays 0, the end runs on")
    func thirty() {
        let frames = VideoFrames(timescale: 3_000, starts: (0..<90).map { Int64($0 * 100) }, end: 9_000)
        let snapped = frames.snap([0..<1.01, 1.45..<1.4834, 2.9..<3], length: 3)
        #expect(snapped == [0..<1.0, 1.4666666666666666..<1.5, 2.9..<Double.infinity])
        #expect(frames.boundary(nearest: 0.05) == 200)
        #expect(frames.boundary(nearest: 2.99) == 9_000)
        #expect(frames.boundary(nearest: -1) == 0)
        #expect(frames.boundary(nearest: 99) == 9_000)
    }

    @Test("at 29.97 the bounds land on 1001-tick frames, exactly")
    func ntsc() {
        let frames = VideoFrames(timescale: 30_000, starts: (0..<300).map { Int64($0 * 1_001) }, end: 300_300)
        #expect(frames.boundary(nearest: 1.0) == 30_030)
        #expect(frames.boundary(nearest: 5.0) == 150_150)
        let snapped = frames.snap([1.0..<5.0], length: 10.01)
        #expect(snapped == [1.001..<5.005])
    }

    @Test("irregular frame times snap to their own starts")
    func irregular() {
        let frames = VideoFrames(timescale: 600, starts: [0, 20, 40, 80, 100, 160, 180], end: 200)
        #expect(frames.boundary(nearest: 0.11) == 80)
        #expect(frames.boundary(nearest: 0.2) == 100)
        #expect(frames.boundary(nearest: 0.21) == 100)
        #expect(frames.boundary(nearest: 0.22) == 160)
        #expect(frames.index(near: 161) == 5)
        #expect(frames.index(near: 135) == nil)
        #expect(frames.duration(of: 4) == 60)
        #expect(frames.duration(of: 6) == 20)
    }

    @Test("a generated 29.97 clip reads its frame times from the sample table, on the movie's timeline")
    func readsFrameTimes() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-frames-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await TestVideo.write(.ntsc(seconds: 2), to: url)

        let frames = try #require(try await VideoFrames.load(url))

        #expect(frames.timescale == 30_000)
        #expect(frames.starts == (0..<60).map { Int64($0 * 1_001) })
        #expect(frames.end == 60_060)
        #expect(frames.stored == 60)
    }
}
