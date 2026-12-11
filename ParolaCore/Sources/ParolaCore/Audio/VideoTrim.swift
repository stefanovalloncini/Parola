import AVFoundation
import Foundation
import VideoToolbox

/// What a trim needs to know about a recording's picture, and the rules for which pictures it takes: one H.264 or HEVC
/// track in a `.mov`, `.mp4` or `.m4v`, with sound that starts with it and no subtitle, caption or chapter tracks.
public enum VideoTrim {
    public enum Codec: Sendable, Equatable {
        case h264, hevc, hevc10
    }

    public struct Colour: Sendable, Equatable {
        public let primaries: String
        public let transfer: String
        public let matrix: String
    }

    /// A timecode track's format and the frame number its first sample holds.
    public struct Timecode: Sendable, Equatable {
        public let subtype: FourCharCode
        public let frameDuration: CMTime
        public let quanta: UInt32
        public let flags: UInt32
        public let start: Int64
    }

    public struct Source: Sendable, Equatable {
        public let fileType: AVFileType
        public let fileExtension: String
        public let codec: Codec
        public let width: Int
        public let height: Int
        public let fullRange: Bool
        public let transform: CGAffineTransform
        public let colour: Colour?
        /// The picture's average bit rate, bits a second; 0 when the file doesn't say.
        public let bitRate: Int
        public let frameRate: Float
        public let frames: VideoFrames
        /// Only a `.mov` keeps one.
        public let timecode: Timecode?
        public let soundBitRate: Int
        /// How long the sound plays in the movie: what reading it must count to.
        public let soundSeconds: Double
        /// The movie's clock, which that length is counted in.
        public let soundClock: Int32
        public let soundLanguage: String?
    }

    /// What `check` reads from a file, for the rules alone.
    struct Facts: Sendable, Equatable {
        var fileExtension: String
        var isProtected = false
        var isReadable = true
        var videoTracks = 1
        var textTracks = 0
        /// Tracks other than picture, sound, timed metadata, a `.mov`'s timecode and the text ones counted above.
        var otherTracks = 0
        /// A `.mov` timecode track that can't be read, or one of several, or one with more than one sample.
        var timecodeUnusable = false
        var hasAlpha = false
        /// A pixel shape, field order or clean aperture the writer wouldn't keep.
        var unusualPicture = false
        var codec: Codec?
        /// Every edit of the sound track, empty ones too.
        var soundEdits = 1
        var soundStart = 0.0
        var soundScaled = false
        var soundEnd = 0.0
        var pictureEnd = 0.0
        var frameSeconds = 1.0 / 30
    }

    static let containers: [String: AVFileType] = ["mov": .mov, "mp4": .mp4, "m4v": .m4v]
    static let keyframeSeconds = 2.0

    /// The first rule a file breaks, or nil when its picture can be trimmed.
    static func refusal(_ facts: Facts) -> TrimRefusal? {
        if containers[facts.fileExtension] == nil { return .videoContainer }
        if facts.isProtected { return .protectedMedia }
        if !facts.isReadable { return .unreadable }
        if facts.videoTracks > 1 { return .severalVideoTracks }
        if facts.textTracks > 0 { return .textTracks }
        if facts.otherTracks > 0 || facts.timecodeUnusable { return .otherTracks }
        if facts.hasAlpha { return .transparency }
        if facts.codec == nil || facts.unusualPicture { return .videoCodec }
        if facts.soundEdits != 1 || facts.soundStart != 0 || facts.soundScaled { return .soundAndPictureApart }
        if abs(facts.pictureEnd - facts.soundEnd) > AudioTrim.lengthSlack { return .soundAndPictureApart }
        return nil
    }

    /// A file macOS can't open at all: a video in a container outside the list is named for its kind, anything else is unreadable.
    static func unopenableRefusal(fileExtension: String) -> TrimRefusal {
        let name = fileExtension.lowercased()
        return containers[name] == nil && FolderWatcher.videoExtensions.contains(name) ? .videoContainer : .unreadable
    }

    /// What a trim of the picture needs, or the first rule it breaks; a track or format that won't load is refused, not taken for no picture.
    static func check(
        _ media: URL, asset: AVURLAsset, video: AVAssetTrack, sound: AVAssetTrack,
        writes: ([String: Any], AVMediaType, AVFileType) -> Bool = canWrite
    ) async throws -> Source {
        let read: (Facts, Source?)
        do {
            read = try await load(media, asset: asset, video: video, sound: sound)
        } catch let refusal as TrimRefusal {
            throw refusal
        } catch {
            throw TrimRefusal.unreadable
        }
        if let refusal = refusal(read.0) { throw refusal }
        guard let source = read.1, source.frames.count > 0 else { throw TrimRefusal.unreadable }
        if source.colour != nil, writes(pictureSettings(source), .video, source.fileType) { return source }
        let fallback = source.with(colour: try source.colour.flatMap(colourFallback))
        guard writes(pictureSettings(fallback), .video, source.fileType) else { throw TrimRefusal.videoCodec }
        return fallback
    }

    /// Tags to write when the writer won't take the source's: none for SDR; HDR untagged would play washed out, so it refuses.
    static func colourFallback(_ colour: Colour) throws -> Colour? {
        let hdr = [AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoTransferFunction_SMPTE_ST_2084_PQ]
        if hdr.contains(colour.transfer) { throw TrimRefusal.videoCodec }
        return nil
    }

    private static func load(_ media: URL, asset: AVURLAsset, video: AVAssetTrack, sound: AVAssetTrack) async throws -> (Facts, Source?) {
        let fileExtension = media.pathExtension.lowercased()
        var facts = Facts(fileExtension: fileExtension)
        (facts.isProtected, facts.isReadable) = try await asset.load(.hasProtectedContent, .isReadable)
        let tracks = try await asset.load(.tracks)
        let quickTime = containers[fileExtension] == .mov
        facts.videoTracks = tracks.count(where: { $0.mediaType == .video })
        facts.textTracks = tracks.count(where: { [.text, .subtitle, .closedCaption].contains($0.mediaType) })
        facts.otherTracks = tracks.count(where: { track in
            let kept: [AVMediaType] = quickTime ? [.video, .audio, .metadata, .timecode] : [.video, .audio, .metadata]
            return !kept.contains(track.mediaType) && ![.text, .subtitle, .closedCaption].contains(track.mediaType)
        })
        if !(try await asset.load(.availableChapterLocales)).isEmpty { facts.textTracks += 1 }
        let (descriptions, size, transform, bitRate, frameRate, shortest, range) = try await video.load(
            .formatDescriptions, .naturalSize, .preferredTransform, .estimatedDataRate, .nominalFrameRate, .minFrameDuration, .timeRange
        )
        if shortest.isValid, shortest.seconds > 0 { facts.frameSeconds = shortest.seconds }
        facts.pictureEnd = range.end.seconds
        facts.hasAlpha = descriptions.contains(where: hasAlpha)
        facts.unusualPicture = descriptions.contains { !isPlainPicture($0) }
        let codecs = descriptions.map(codec)
        facts.codec = codecs.allSatisfy { $0 == codecs.first } ? codecs.first ?? nil : nil
        let (edits, soundRate, language, soundScale) = try await sound.load(.segments, .estimatedDataRate, .languageCode, .naturalTimeScale)
        facts.soundEdits = edits.count
        let heard = edits.first.map(\.timeMapping)
        facts.soundStart = edits.first.map { $0.isEmpty ? -1 : $0.timeMapping.target.start.seconds } ?? 0
        facts.soundScaled = heard.map { abs($0.source.duration.seconds - $0.target.duration.seconds) * Double(max(1, soundScale)) > 1 } ?? false
        facts.soundEnd = heard.map { CMTimeRangeGetEnd($0.target).seconds } ?? 0
        let clock = quickTime ? try await timecode(in: asset) : .none
        facts.timecodeUnusable = clock == .unusable
        guard refusal(facts) == nil, let codec = facts.codec, let fileType = containers[fileExtension], let first = descriptions.first else {
            return (facts, nil)
        }
        let frames = try await VideoFrames.load(video)
        guard abs(frames.seconds(frames.end) - range.end.seconds) <= facts.frameSeconds + 1e-6 else { throw TrimRefusal.unreadable }
        let source = Source(
            fileType: fileType, fileExtension: fileExtension, codec: codec,
            width: Int(size.width.rounded()), height: Int(size.height.rounded()),
            fullRange: extensions(of: first)[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool ?? false,
            transform: transform, colour: colour(of: first), bitRate: Int(bitRate), frameRate: frameRate, frames: frames,
            timecode: clock.timecode, soundBitRate: Int(soundRate), soundSeconds: heard?.target.duration.seconds ?? 0,
            soundClock: heard?.target.duration.timescale ?? 1,
            soundLanguage: language.flatMap { $0 == "und" ? nil : $0 }
        )
        return (facts, source)
    }

    /// Square pixels, one field and no clean aperture smaller than the frame: what the writer keeps as it was.
    static func isPlainPicture(_ description: CMFormatDescription) -> Bool {
        let values = extensions(of: description)
        if let ratio = values[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
           let across = number(ratio[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String]),
           let down = number(ratio[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String]),
           abs(across - down) > 1e-6 { return false }
        if let fields = values[kCMFormatDescriptionExtension_FieldCount as String] as? Int, fields > 1 { return false }
        if let aperture = values[kCMFormatDescriptionExtension_CleanAperture as String] as? [String: Any] {
            let size = CMVideoFormatDescriptionGetDimensions(description)
            let width = number(aperture[kCMFormatDescriptionKey_CleanApertureWidth as String]) ?? Double(size.width)
            let height = number(aperture[kCMFormatDescriptionKey_CleanApertureHeight as String]) ?? Double(size.height)
            if width < Double(size.width) - 0.5 || height < Double(size.height) - 0.5 { return false }
        }
        return true
    }

    /// A number in a format description, written either as a number or as a fraction of two.
    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let pair = value as? [NSNumber], pair.count == 2, pair[1].doubleValue != 0 { return pair[0].doubleValue / pair[1].doubleValue }
        return nil
    }

    private static func extensions(of description: CMFormatDescription) -> [String: Any] {
        CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
    }

    private static func hasAlpha(_ description: CMFormatDescription) -> Bool {
        CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_HEVCWithAlpha
            || extensions(of: description)[kCMFormatDescriptionExtension_ContainsAlphaChannel as String] as? Bool == true
    }

    /// H.264 up to High, and 4:2:0 HEVC in 8 or 10 bits; nil for anything the encoder couldn't write back as it was.
    static func codec(_ description: CMFormatDescription) -> Codec? {
        let atoms = extensions(of: description)[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]
        switch CMFormatDescriptionGetMediaSubType(description) {
        case kCMVideoCodecType_H264, FourCharCode(0x6176_6333):
            guard let avcC = atoms?["avcC"] as? Data, avcC.count > 1 else { return nil }
            return [66, 77, 88, 100].contains(avcC[avcC.startIndex + 1]) ? .h264 : nil
        case kCMVideoCodecType_HEVC, FourCharCode(0x6865_7631):
            guard let hvcC = atoms?["hvcC"] as? Data, hvcC.count > 18, atoms?["lhvC"] == nil else { return nil }
            for key in ["dvcC", "dvvC", "dvwC"] {
                if let vision = atoms?[key] as? Data, vision.count > 2, vision[vision.startIndex + 2] >> 1 != 8 { return nil }
            }
            let chroma = hvcC[hvcC.startIndex + 16] & 0x3
            let depth = 8 + Int(hvcC[hvcC.startIndex + 17] & 0x7)
            guard chroma == 1 else { return nil }
            return depth == 8 ? .hevc : depth == 10 ? .hevc10 : nil
        default:
            return nil
        }
    }

    private static func colour(of description: CMFormatDescription) -> Colour? {
        let values = extensions(of: description)
        guard let primaries = values[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
              let transfer = values[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
              let matrix = values[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        else { return nil }
        return Colour(primaries: primaries, transfer: transfer, matrix: matrix)
    }

    enum Clock: Equatable {
        case none
        case unusable
        case usable(Timecode)

        var timecode: Timecode? {
            if case .usable(let timecode) = self { timecode } else { nil }
        }
    }

    /// A `.mov`'s timecode, when it has one the render can move on: a single track with a single sample it can read.
    private static func timecode(in asset: AVURLAsset) async throws -> Clock {
        let tracks = try await asset.loadTracks(withMediaType: .timecode)
        guard let track = tracks.first else { return .none }
        guard tracks.count == 1, let format = try await track.load(.formatDescriptions).first else { return .unusable }
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let width: Int
        switch subtype {
        case kCMTimeCodeFormatType_TimeCode32: width = 4
        case kCMTimeCodeFormatType_TimeCode64: width = 8
        default: return .unusable
        }
        guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(), cursor.stepInDecodeOrder(byCount: 1) == 0,
              let start = MediaTimecode.firstFrame(of: track, in: asset, width: width) else { return .unusable }
        return .usable(Timecode(
            subtype: subtype, frameDuration: CMTimeCodeFormatDescriptionGetFrameDuration(format),
            quanta: CMTimeCodeFormatDescriptionGetFrameQuanta(format), flags: CMTimeCodeFormatDescriptionGetTimeCodeFlags(format),
            start: start
        ))
    }

    /// The writer's settings for the picture: the source's codec, size, colour and average rate, a keyframe every 2 s.
    static func pictureSettings(_ source: Source) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoMaxKeyFrameIntervalDurationKey: keyframeSeconds,
            AVVideoAllowFrameReorderingKey: true,
        ]
        if source.bitRate > 0 { compression[AVVideoAverageBitRateKey] = source.bitRate }
        if source.frameRate > 0 { compression[AVVideoExpectedSourceFrameRateKey] = source.frameRate }
        var settings: [String: Any] = [AVVideoWidthKey: source.width, AVVideoHeightKey: source.height]
        switch source.codec {
        case .h264:
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .hevc:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        case .hevc10:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        if let colour = source.colour {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: colour.primaries,
                AVVideoTransferFunctionKey: colour.transfer,
                AVVideoYCbCrMatrixKey: colour.matrix,
            ]
        }
        return settings
    }

    /// The kept parts of a recording as time ranges to lay end to end for a player: on the picture's own ticks when there
    /// is a picture, since on a 48 kHz grid a join can land just before a frame and show the cut one.
    public static func playerRanges(_ kept: [Range<Double>], frames: VideoFrames?) -> [CMTimeRange] {
        kept.filter { $0.upperBound > $0.lowerBound }.map { range in
            guard let frames else {
                return CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 48_000),
                                   end: CMTime(seconds: range.upperBound, preferredTimescale: 48_000))
            }
            return CMTimeRange(start: frames.time(frames.ticks(range.lowerBound)), end: frames.time(frames.ticks(range.upperBound)))
        }
    }

    /// Whether a writer of `fileType` takes `settings` for a track of `type`; nothing is written to ask.
    static func canWrite(_ settings: [String: Any], _ type: AVMediaType, as fileType: AVFileType) -> Bool {
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trim-probe-\(UUID().uuidString)")
        guard let writer = try? AVAssetWriter(outputURL: probe, fileType: fileType) else { return false }
        return writer.canApply(outputSettings: settings, forMediaType: type)
    }
}

extension VideoTrim.Source {
    func with(colour: VideoTrim.Colour?) -> VideoTrim.Source {
        VideoTrim.Source(
            fileType: fileType, fileExtension: fileExtension, codec: codec, width: width, height: height, fullRange: fullRange,
            transform: transform, colour: colour, bitRate: bitRate, frameRate: frameRate, frames: frames, timecode: timecode,
            soundBitRate: soundBitRate, soundSeconds: soundSeconds, soundClock: soundClock, soundLanguage: soundLanguage
        )
    }
}
