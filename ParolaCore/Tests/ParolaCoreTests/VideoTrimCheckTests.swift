import AVFoundation
import Foundation
import ParolaTestSupport
import Testing
@testable import ParolaCore

@Suite("Reading a video for a trim", .serialized)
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

    @Test("a video macOS can't open is refused for its kind of file, before its sound is read")
    func refusesUnopenableVideoContainers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["clip.mkv", "clip.webm", "clip.avi", "clip.wmv"] {
            let url = folder.appendingPathComponent(name)
            try Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x02, 0x03, 0x04]).write(to: url)
            await #expect(throws: TrimRefusal.videoContainer, "\(name)") { _ = try await check(url, seconds: 1) }
        }
    }

    @Test("a file macOS can't open that is not a video, or is in a trimmable container, is refused as unreadable")
    func refusesUnopenableFilesAsUnreadable() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["broken.mov", "broken.mp4", "broken.m4a", "broken.wav", "broken.ogg"] {
            let url = folder.appendingPathComponent(name)
            try Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07]).write(to: url)
            await #expect(throws: TrimRefusal.unreadable, "\(name)") { _ = try await check(url, seconds: 1) }
        }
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
        await #expect(throws: TrimRefusal.soundAndPictureApart) { _ = try await check(url, seconds: 2) }
    }

    @Test("sound behind a gap of 10 ms is refused: reading it would start at the encoder's priming, 34 ms off the picture")
    func refusesSoundBehindAGap() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 2)
        spec.soundStart = 0.01
        let url = try await movie("screen.mov", spec)
        await #expect(throws: TrimRefusal.soundAndPictureApart) { _ = try await check(url, seconds: 2) }
    }

    @Test("sound whose single edit runs 0.3 s past what is stored is refused by the count of what reads, though its edit passes")
    func backstopAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await movie("stretched.mov", TestVideo.Spec(seconds: 3))
        try TestVideo.stretchSoundEdit(in: url, by: 0.3)
        await #expect(throws: TrimRefusal.soundAndPictureApart) { _ = try await check(url, seconds: 3.3) }
    }

    /// A writer that takes the picture's settings only without colour tags.
    private static func refusingTags(_ settings: [String: Any], _ type: AVMediaType, _ fileType: AVFileType) -> Bool {
        settings[AVVideoColorPropertiesKey] == nil && VideoTrim.canWrite(settings, type, as: fileType)
    }

    @Test("through the check, HLG whose tags the writer won't take is refused, not written untagged")
    func hdrTagsTheWriterRefuses() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 1)
        spec.codec = .hevc10HLG
        let url = try await movie("hdr.mov", spec)
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let sound = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let tagged = try await VideoTrim.check(url, asset: asset, video: video, sound: sound)
        #expect(tagged.colour?.transfer == AVVideoTransferFunction_ITU_R_2100_HLG)

        await #expect(throws: TrimRefusal.videoCodec) {
            _ = try await VideoTrim.check(url, asset: asset, video: video, sound: sound, writes: Self.refusingTags)
        }
    }

    @Test("a picture that runs 0.7 s past its sound is refused as sound and picture apart, not as a short file")
    func refusesPictureLongerThanSound() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var spec = TestVideo.Spec(seconds: 3)
        spec.soundEnd = 2.3
        let url = try await movie("long-picture.mov", spec)
        await #expect(throws: TrimRefusal.soundAndPictureApart) { _ = try await check(url, seconds: 3) }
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
        #expect(VideoTrim.refusal(pieces) == .soundAndPictureApart)
        var late = fine
        late.soundStart = 0.01
        #expect(VideoTrim.refusal(late) == .soundAndPictureApart)
        var scaled = fine
        scaled.soundScaled = true
        #expect(VideoTrim.refusal(scaled) == .soundAndPictureApart)
        var apart = fine
        apart.pictureEnd = 10
        apart.soundEnd = 9.4
        #expect(VideoTrim.refusal(apart) == .soundAndPictureApart)
        apart.soundEnd = 9.6
        #expect(VideoTrim.refusal(apart) == nil)
        var depth = fine
        depth.otherTracks = 1
        #expect(VideoTrim.refusal(depth) == .otherTracks)
        var clock = fine
        clock.timecodeUnusable = true
        #expect(VideoTrim.refusal(clock) == .otherTracks)
        var anamorphic = fine
        anamorphic.unusualPicture = true
        #expect(VideoTrim.refusal(anamorphic) == .videoCodec)
    }

    private static func data(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16) ?? 0
        })
    }

    private static let hvcC8 = data("010160000000b000000000003cf000fcfdf8f800000b03a0")
    private static let hvcC10 = data("010220000000b000000000003cf000fcfdfafa00000b03a0")

    private static func description(
        _ codec: CMVideoCodecType = kCMVideoCodecType_HEVC, atoms: [String: Any], extra: [String: Any] = [:]
    ) throws -> CMFormatDescription {
        var extensions = extra
        extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = atoms
        var out: CMFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: codec, width: 320, height: 180, extensions: extensions as CFDictionary, formatDescriptionOut: &out
        )
        return try #require(out)
    }

    @Test("spatial video and Dolby Vision profiles other than 8 are another format; HEVC with profile 8 passes")
    func layeredAndVision() throws {
        #expect(VideoTrim.codec(try Self.description(atoms: ["hvcC": Self.hvcC8])) == .hevc)
        #expect(VideoTrim.codec(try Self.description(atoms: ["hvcC": Self.hvcC8, "lhvC": Self.data("01f000fcfaf8")])) == nil)
        #expect(VideoTrim.codec(try Self.description(atoms: ["hvcC": Self.hvcC10, "dvvC": Self.data("0100100d40")])) == .hevc10)
        #expect(VideoTrim.codec(try Self.description(atoms: ["hvcC": Self.hvcC10, "dvcC": Self.data("01000a0d40")])) == nil)
    }

    @Test("pixels that aren't square, two fields and a clean aperture smaller than the frame would change the picture")
    func unusualPictures() throws {
        let atoms: [String: Any] = ["hvcC": Self.hvcC8]
        #expect(VideoTrim.isPlainPicture(try Self.description(atoms: atoms)))
        let wide = [kCMFormatDescriptionExtension_PixelAspectRatio as String: [
            kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String: 4,
            kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String: 3,
        ]]
        #expect(!VideoTrim.isPlainPicture(try Self.description(atoms: atoms, extra: wide)))
        let square = [kCMFormatDescriptionExtension_PixelAspectRatio as String: [
            kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String: 1,
            kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String: 1,
        ]]
        #expect(VideoTrim.isPlainPicture(try Self.description(atoms: atoms, extra: square)))
        let fields = [kCMFormatDescriptionExtension_FieldCount as String: 2]
        #expect(!VideoTrim.isPlainPicture(try Self.description(atoms: atoms, extra: fields)))
        let cropped = [kCMFormatDescriptionExtension_CleanAperture as String: [
            kCMFormatDescriptionKey_CleanApertureWidth as String: 300, kCMFormatDescriptionKey_CleanApertureHeight as String: 180,
            kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String: 0, kCMFormatDescriptionKey_CleanApertureVerticalOffset as String: 0,
        ]]
        #expect(!VideoTrim.isPlainPicture(try Self.description(atoms: atoms, extra: cropped)))
    }

    @Test("when the writer won't take the colour tags, SDR goes untagged and HDR is refused")
    func colourFallback() throws {
        let sdr = VideoTrim.Colour(primaries: "ITU_R_709_2", transfer: "ITU_R_709_2", matrix: "ITU_R_709_2")
        #expect(try VideoTrim.colourFallback(sdr) == nil)
        let hlg = VideoTrim.Colour(primaries: "ITU_R_2020", transfer: AVVideoTransferFunction_ITU_R_2100_HLG, matrix: "ITU_R_2020")
        #expect(throws: TrimRefusal.videoCodec) { _ = try VideoTrim.colourFallback(hlg) }
        let pq = VideoTrim.Colour(primaries: "ITU_R_2020", transfer: AVVideoTransferFunction_SMPTE_ST_2084_PQ, matrix: "ITU_R_2020")
        #expect(throws: TrimRefusal.videoCodec) { _ = try VideoTrim.colourFallback(pq) }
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
        #expect(estimate == Int64(Double(video.bitRate + (fromTrack ?? 0)) / 8 * 1.5 * 1.3) + 65_536)
    }

    @Test("a movie whose sound stops decoding partway is refused as unreadable")
    func unreadableSound() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "mp4"))
        await #expect(throws: TrimRefusal.unreadable) {
            _ = try await AudioTrim.check(media: fixture, transcript: Self.transcript(seconds: 3), duration: nil)
        }
    }
}

@Suite("Cuts on a picture's ticks")
struct VideoFramesSnapTests {
    @Test("a bound lands on the track's nearest tick, inside a frame if that is where it falls; 0 stays 0, the end runs on")
    func onTicks() {
        let frames = VideoFrames(timescale: 600, starts: [0, 600, 60_000], end: 60_600)
        let cuts = frames.onTicks([0..<1.0004, 10.05..<20.5, 99..<101], length: 101)
        #expect(cuts == [0..<1.0, 10.05..<20.5, 99..<Double.infinity])
        #expect(frames.ticks(10.05) == 6_030)
    }

    @Test("at 29.97 a typed time stays as typed, on the 30 000 tick clock")
    func ntsc() {
        let frames = VideoFrames(timescale: 30_000, starts: (0..<300).map { Int64($0 * 1_001) }, end: 300_300)
        #expect(frames.onTicks([1.0..<5.0], length: 10.01) == [1.0..<5.0])
    }

    @Test("a frame's length and the frame near a time, for matching decoded frames to the table")
    func irregular() {
        let frames = VideoFrames(timescale: 600, starts: [0, 20, 40, 80, 100, 160, 180], end: 200)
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
