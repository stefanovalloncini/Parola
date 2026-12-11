import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Short movies for video tests, written with `AVAssetWriter`. Each frame carries its number as twelve black and white
/// blocks across the top; the sound is a quiet tone with a 1 ms click at 0.1 s and every half second after.
public enum TestVideo {
    public enum Codec: Sendable {
        case h264, hevc, hevc10HLG, proRes, hevcWithAlpha
    }

    public struct Spec: Sendable {
        public var width = 320
        public var height = 180
        public var codec: Codec = .h264
        /// When each frame starts, in `timescale` units; the last frame lasts as long as the one before it.
        public var frameTimes: [Int64]
        public var timescale: Int32
        public var keyframeSeconds = 1.0
        public var transform: CGAffineTransform = .identity
        /// The first frame's number in a timecode track at 30 frames a second, QuickTime files only.
        public var timecodeStart: Int32?
        public var secondVideoTrack = false
        /// The same sound twice, on two tracks.
        public var secondSoundTrack = false
        public var closedCaptions = false
        /// Where the sound starts in the movie; nil writes no sound.
        public var soundStart: Double? = 0
        /// Where the sound ends; the picture's end when nil.
        public var soundEnd: Double?
        /// 16-bit PCM in place of AAC, in a QuickTime file.
        public var pcmSound = false
        public var soundLanguage: String?
        public var soundRate = TestVideo.soundRate
        /// The movie's own clock, which its edits are written in; the writer picks one when nil.
        public var movieTimescale: Int32?
        /// Writes the movie in fragments of this many seconds, as some recorders do.
        public var fragmentSeconds: Double?
        public var title: String?
        /// Fills the picture below the number with noise, so the encoder spends its whole bit rate.
        public var noise = false

        /// Constant frames at `fps`, as long as `seconds`.
        public init(seconds: Double, fps: Int = 30) {
            timescale = Int32(fps * 100)
            frameTimes = (0..<Int((seconds * Double(fps)).rounded())).map { Int64($0 * 100) }
        }

        /// 29.97 frames a second, as NTSC video runs.
        public static func ntsc(seconds: Double) -> Spec {
            var spec = Spec(seconds: seconds)
            spec.timescale = 30_000
            spec.frameTimes = (0..<Int((seconds * 30_000 / 1_001).rounded())).map { Int64($0 * 1_001) }
            return spec
        }

        /// Frames that start at the given ticks of `timescale`.
        public static func times(_ ticks: [Int64], timescale: Int32) -> Spec {
            var spec = Spec(seconds: 0)
            spec.timescale = timescale
            spec.frameTimes = ticks
            return spec
        }

        public var frameDuration: Int64 {
            frameTimes.count > 1 ? frameTimes[frameTimes.count - 1] - frameTimes[frameTimes.count - 2] : Int64(timescale) / 30
        }

        public var seconds: Double {
            Double((frameTimes.last ?? 0) + frameDuration) / Double(timescale)
        }
    }

    public static let soundRate = 48_000.0
    public static let blocks = 12

    public static func clickTimes(until seconds: Double) -> [Double] {
        stride(from: 0.1, to: seconds, by: 0.5).map { $0 }
    }

    public enum Failure: Error {
        case writer(String)
    }

    /// Writes `spec` to `url`, a `.mov`, `.mp4`, `.m4v` or `.3gp` by its extension. The writer's waits run on a
    /// dispatch thread: blocking the Swift pool with them hangs every test that writes at the same time.
    public static func write(_ spec: Spec, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try writeNow(spec, to: url) })
            }
        }
    }

    private static func writeNow(_ spec: Spec, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType(of: url))
        if let fragment = spec.fragmentSeconds { writer.movieFragmentInterval = CMTime(seconds: fragment, preferredTimescale: 600) }
        if let scale = spec.movieTimescale { writer.movieTimeScale = scale }
        if let title = spec.title {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierTitle
            item.value = title as NSString
            writer.metadata = [item]
        }
        let (video, adaptor) = videoInput(spec)
        writer.add(video)
        var extra: (AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor)?
        if spec.secondVideoTrack {
            let second = videoInput(spec)
            writer.add(second.0)
            extra = second
        }
        let sounds = spec.soundStart.map { _ in (spec.secondSoundTrack ? [soundInput(spec), soundInput(spec)] : [soundInput(spec)]) } ?? []
        for sound in sounds { writer.add(sound) }
        let timecode = spec.timecodeStart.map { _ in timecodeInput() }
        if let timecode {
            writer.add(timecode)
            video.addTrackAssociation(withTrackOf: timecode, type: AVAssetTrack.AssociationType.timecode.rawValue)
        }
        let captions = spec.closedCaptions ? captionInput() : nil
        if let captions { writer.add(captions) }
        guard writer.startWriting() else { throw Failure.writer("start: \(String(describing: writer.error))") }
        writer.startSession(atSourceTime: .zero)

        if let timecode, let start = spec.timecodeStart {
            try append(timecodeSample(start: start, spec: spec, format: timecode.sourceFormatHint), to: timecode, writer: writer)
            timecode.markAsFinished()
        }
        if let captions {
            try append(captionSample(spec: spec, format: captions.sourceFormatHint), to: captions, writer: writer)
            captions.markAsFinished()
        }

        var frame = 0
        var soundFrames = 0
        let soundStartFrame = Int(((spec.soundStart ?? 0) * spec.soundRate).rounded())
        let soundTotal = Int(((spec.soundEnd ?? spec.seconds) * spec.soundRate).rounded()) - soundStartFrame
        var videoDone = spec.frameTimes.isEmpty
        var soundDone = sounds.isEmpty
        while !videoDone || !soundDone {
            var moved = false
            if !videoDone, video.isReadyForMoreMediaData, extra.map({ $0.0.isReadyForMoreMediaData }) ?? true {
                let time = CMTime(value: spec.frameTimes[frame], timescale: spec.timescale)
                for (input, pool) in [(video, adaptor)] + (extra.map { [$0] } ?? []) {
                    guard let buffer = pixelBuffer(pool, spec: spec, frame: frame), pool.append(buffer, withPresentationTime: time) else {
                        throw Failure.writer("frame \(frame): \(String(describing: writer.error))")
                    }
                    if frame == spec.frameTimes.count - 1 { input.markAsFinished() }
                }
                frame += 1
                videoDone = frame == spec.frameTimes.count
                moved = true
            }
            if !soundDone, sounds.allSatisfy(\.isReadyForMoreMediaData) {
                let count = min(4_096, soundTotal - soundFrames)
                if count > 0 {
                    for sound in sounds {
                        guard let sample = soundSample(from: soundStartFrame + soundFrames, count: count, rate: spec.soundRate),
                              sound.append(sample) else {
                            throw Failure.writer("sound: \(String(describing: writer.error))")
                        }
                    }
                    soundFrames += count
                }
                if soundFrames >= soundTotal {
                    for sound in sounds { sound.markAsFinished() }
                    soundDone = true
                }
                moved = true
            }
            if writer.status == .failed { throw Failure.writer("\(String(describing: writer.error))") }
            if !moved { usleep(200) }
        }
        let pictureEnd = CMTime(value: (spec.frameTimes.last ?? 0) + spec.frameDuration, timescale: spec.timescale)
        writer.endSession(atSourceTime: CMTimeMaximum(pictureEnd, CMTime(seconds: spec.soundEnd ?? 0, preferredTimescale: 48_000)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw Failure.writer("finish: \(String(describing: writer.error))") }
    }

    private static func fileType(of url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "mov": .mov
        case "m4v": .m4v
        case "3gp": .mobile3GPP
        default: .mp4
        }
    }

    private static func videoInput(_ spec: Spec) -> (AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor) {
        var compression: [String: Any] = [AVVideoMaxKeyFrameIntervalDurationKey: spec.keyframeSeconds]
        var settings: [String: Any] = [AVVideoWidthKey: spec.width, AVVideoHeightKey: spec.height]
        switch spec.codec {
        case .h264:
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoAllowFrameReorderingKey] = true
            compression[AVVideoAverageBitRateKey] = 400_000
        case .hevc:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            compression[AVVideoAllowFrameReorderingKey] = true
            compression[AVVideoAverageBitRateKey] = 400_000
        case .hevc10HLG:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            compression[AVVideoAverageBitRateKey] = 600_000
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        case .proRes:
            settings[AVVideoCodecKey] = AVVideoCodecType.proRes422
            compression = [:]
        case .hevcWithAlpha:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevcWithAlpha
            compression = [:]
        }
        if !compression.isEmpty { settings[AVVideoCompressionPropertiesKey] = compression }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = spec.transform
        input.mediaTimeScale = spec.timescale
        let format = spec.codec == .hevc10HLG ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: spec.width,
            kCVPixelBufferHeightKey as String: spec.height,
        ])
        return (input, adaptor)
    }

    private static func soundInput(_ spec: Spec) -> AVAssetWriterInput {
        let settings: [String: Any] = spec.pcmSound
            ? [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: spec.soundRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
            : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: spec.soundRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        if let language = spec.soundLanguage { input.languageCode = language }
        return input
    }

    private static func timecodeInput() -> AVAssetWriterInput {
        var format: CMTimeCodeFormatDescription?
        CMTimeCodeFormatDescriptionCreate(
            allocator: nil, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32, frameDuration: CMTime(value: 1, timescale: 30),
            frameQuanta: 30, flags: 0, extensions: nil, formatDescriptionOut: &format
        )
        return AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: format)
    }

    private static func captionInput() -> AVAssetWriterInput {
        var format: CMFormatDescription?
        CMFormatDescriptionCreate(
            allocator: nil, mediaType: kCMMediaType_ClosedCaption, mediaSubType: kCMClosedCaptionFormatType_CEA608,
            extensions: nil, formatDescriptionOut: &format
        )
        return AVAssetWriterInput(mediaType: .closedCaption, outputSettings: nil, sourceFormatHint: format)
    }

    private static func append(_ sample: CMSampleBuffer?, to input: AVAssetWriterInput, writer: AVAssetWriter) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw Failure.writer("\(String(describing: writer.error))") }
            usleep(200)
        }
        guard let sample, input.append(sample) else { throw Failure.writer("\(input.mediaType.rawValue): \(String(describing: writer.error))") }
    }

    private static func dataSample(_ bytes: [UInt8], format: CMFormatDescription?, duration: CMTime) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block
        )
        guard let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample
        )
        return sample
    }

    private static func timecodeSample(start: Int32, spec: Spec, format: CMFormatDescription?) -> CMSampleBuffer? {
        let value = UInt32(bitPattern: start)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        return dataSample(bytes, format: format, duration: CMTime(seconds: spec.seconds, preferredTimescale: spec.timescale))
    }

    private static func captionSample(spec: Spec, format: CMFormatDescription?) -> CMSampleBuffer? {
        dataSample([0x00, 0x00, 0x00, 0x0A, 0x63, 0x64, 0x61, 0x74, 0x94, 0x20], format: format, duration: CMTime(seconds: spec.seconds, preferredTimescale: 600))
    }

    private static func pixelBuffer(_ adaptor: AVAssetWriterInputPixelBufferAdaptor, spec: Spec, frame: Int) -> CVPixelBuffer? {
        guard let pool = adaptor.pixelBufferPool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let band = spec.height / 8
        let block = spec.width / 16
        func bit(_ x: Int) -> Bool { x < blocks * block && (frame >> (blocks - 1 - x / block)) & 1 == 1 }
        if spec.codec == .hevc10HLG {
            let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt16.self)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) / 2
            let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt16.self)
            let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) / 2
            for y in 0..<spec.height {
                for x in 0..<spec.width {
                    let value: UInt16 = y < band ? (bit(x) ? 940 : 64) : 400
                    luma[y * lumaRow + x] = value << 6
                }
            }
            for y in 0..<spec.height / 2 {
                for x in 0..<spec.width { chroma[y * chromaRow + x] = 512 << 6 }
            }
        } else {
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<spec.height {
                for x in 0..<spec.width {
                    let grain = UInt8(truncatingIfNeeded: (x &* 73_856_093) ^ (y &* 19_349_663) ^ (frame &* 83_492_791))
                    let value: UInt8 = y < band ? (bit(x) ? 255 : 0) : spec.noise ? grain : 120
                    let pixel = base + y * row + x * 4
                    pixel[0] = value
                    pixel[1] = value
                    pixel[2] = value
                    pixel[3] = spec.codec == .hevcWithAlpha && y >= band ? 128 : 255
                }
            }
        }
        return buffer
    }

    private static func soundSample(from first: Int, count: Int, rate soundRate: Double) -> CMSampleBuffer? {
        var samples = [Float](repeating: 0, count: count * 2)
        let firstClick = Int(0.1 * soundRate)
        let every = Int(0.5 * soundRate)
        for index in 0..<count {
            let n = first + index
            var value = Float(sin(2 * Double.pi * 220 * Double(n) / soundRate)) * 0.02
            if n >= firstClick, (n - firstClick) % every < 48 { value = 0.9 }
            samples[2 * index] = value
            samples[2 * index + 1] = value
        }
        var description = AudioStreamBasicDescription(
            mSampleRate: soundRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &format
        )
        var block: CMBlockBuffer?
        let bytes = count * 8
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block
        )
        guard let block, let format else { return nil }
        samples.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: CMTimeScale(soundRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        return sample
    }
}
