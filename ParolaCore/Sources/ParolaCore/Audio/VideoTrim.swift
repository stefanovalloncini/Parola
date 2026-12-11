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
    }

    /// What `check` reads from a file, for the rules alone.
    struct Facts: Sendable, Equatable {
        var fileExtension: String
        var isProtected = false
        var isReadable = true
        var videoTracks = 1
        var textTracks = 0
        var hasAlpha = false
        var codec: Codec?
        var soundEdits = 1
        var soundStart = 0.0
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
        if facts.hasAlpha { return .transparency }
        if facts.codec == nil { return .videoCodec }
        if facts.soundEdits != 1 || facts.soundStart > facts.frameSeconds + 1e-6 { return .soundStartsLate }
        return nil
    }

    /// What a trim of the picture needs, or the first rule it breaks; a track or format that won't load is refused, not taken for no picture.
    static func check(_ media: URL, asset: AVURLAsset, video: AVAssetTrack, sound: AVAssetTrack) async throws -> Source {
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
        let colourless = source.with(colour: nil)
        if source.colour != nil, canWrite(pictureSettings(source), .video, as: source.fileType) { return source }
        guard canWrite(pictureSettings(colourless), .video, as: source.fileType) else { throw TrimRefusal.videoCodec }
        return colourless
    }

    private static func load(_ media: URL, asset: AVURLAsset, video: AVAssetTrack, sound: AVAssetTrack) async throws -> (Facts, Source?) {
        let fileExtension = media.pathExtension.lowercased()
        var facts = Facts(fileExtension: fileExtension)
        (facts.isProtected, facts.isReadable) = try await asset.load(.hasProtectedContent, .isReadable)
        let tracks = try await asset.load(.tracks)
        facts.videoTracks = tracks.count(where: { $0.mediaType == .video })
        facts.textTracks = tracks.count(where: { [.text, .subtitle, .closedCaption].contains($0.mediaType) })
        if !(try await asset.load(.availableChapterLocales)).isEmpty { facts.textTracks += 1 }
        let (descriptions, size, transform, bitRate, frameRate, shortest) = try await video.load(
            .formatDescriptions, .naturalSize, .preferredTransform, .estimatedDataRate, .nominalFrameRate, .minFrameDuration
        )
        if shortest.isValid, shortest.seconds > 0 { facts.frameSeconds = shortest.seconds }
        facts.hasAlpha = descriptions.contains(where: hasAlpha)
        let codecs = descriptions.map(codec)
        facts.codec = codecs.allSatisfy { $0 == codecs.first } ? codecs.first ?? nil : nil
        let (edits, soundRate) = try await sound.load(.segments, .estimatedDataRate)
        let heard = edits.filter { !$0.isEmpty }
        facts.soundEdits = heard.count
        facts.soundStart = heard.first?.timeMapping.target.start.seconds ?? 0
        guard refusal(facts) == nil, let codec = facts.codec, let fileType = containers[fileExtension], let first = descriptions.first else {
            return (facts, nil)
        }
        let frames = try await VideoFrames.load(video)
        let timecode = fileType == .mov ? try await self.timecode(in: asset) : nil
        let source = Source(
            fileType: fileType, fileExtension: fileExtension, codec: codec,
            width: Int(size.width.rounded()), height: Int(size.height.rounded()),
            fullRange: extensions(of: first)[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool ?? false,
            transform: transform, colour: colour(of: first), bitRate: Int(bitRate), frameRate: frameRate, frames: frames,
            timecode: timecode, soundBitRate: Int(soundRate)
        )
        return (facts, source)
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
            guard let hvcC = atoms?["hvcC"] as? Data, hvcC.count > 18 else { return nil }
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

    private static func timecode(in asset: AVURLAsset) async throws -> Timecode? {
        guard let track = try await asset.loadTracks(withMediaType: .timecode).first,
              let format = try await track.load(.formatDescriptions).first else { return nil }
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let width: Int
        switch subtype {
        case kCMTimeCodeFormatType_TimeCode32: width = 4
        case kCMTimeCodeFormatType_TimeCode64: width = 8
        default: return nil
        }
        guard let start = MediaTimecode.firstFrame(of: track, in: asset, width: width) else { return nil }
        return Timecode(
            subtype: subtype, frameDuration: CMTimeCodeFormatDescriptionGetFrameDuration(format),
            quanta: CMTimeCodeFormatDescriptionGetFrameQuanta(format), flags: CMTimeCodeFormatDescriptionGetTimeCodeFlags(format),
            start: start
        )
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
            soundBitRate: soundBitRate
        )
    }
}
