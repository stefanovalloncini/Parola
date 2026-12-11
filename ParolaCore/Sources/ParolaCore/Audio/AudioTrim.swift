import AVFoundation
import Foundation
import os

/// Why a recording's audio can't be trimmed, or why a trim stopped before it changed anything.
public enum TrimRefusal: Error, Equatable, Sendable {
    case noAudio
    /// The audio is a link or something else that isn't a plain file.
    case notAFile
    /// More than one audio track, or one muxed with others: the render reads only the first.
    case severalTracks
    /// A picture in a codec other than H.264 or HEVC, or one the encoder can't write back as it was.
    case videoCodec
    /// A picture in a file other than a `.mov`, `.mp4` or `.m4v`.
    case videoContainer
    case protectedMedia
    case severalVideoTracks
    case transparency
    /// Subtitle, closed-caption, text or chapter tracks, which a trim would have to move too.
    case textTracks
    /// Tracks a trim would drop: depth, other kinds, or a timecode it can't carry over.
    case otherTracks
    /// Sound that isn't one stretch from the movie's start, or a picture and sound whose lengths differ past the slack.
    case soundAndPictureApart
    /// A picture on a volume that can't clone, where staging the copies would hold the library for minutes.
    case volumeCannotClone
    /// A frame that wouldn't decode during the render.
    case unreadablePicture
    case handPickedTrack
    case skippedAudio
    /// A format only ffmpeg reads, or a part that won't decode.
    case unreadable
    /// A compressed file with more than two channels.
    case tooManyChannels
    /// The file reads to a different length than the transcript was made from.
    case readsShort
    /// The trimmed file came out a different length than the plan says.
    case wrongLength
    case nothingToRemove
    case inRecentlyDeleted
    /// The audio changed between the check and the swap, as when a mic track was folded in.
    case audioChanged
    case notEnoughRoom
    /// The library's volume can't swap two folders in one step.
    case volumeCannotSwap
    /// The Recently Deleted copy to restore from is gone or no longer belongs to the entry.
    case originalGone
}

/// Cuts ranges out of a recording's audio. PCM stays in its own format and is cut to the frame; FLAC and ALAC become
/// ALAC; anything compressed is decoded and encoded once as AAC at the offered bit rate nearest its own.
public enum AudioTrim {
    public enum Output: Sendable, Equatable {
        case pcm(fileExtension: String)
        case alac(bitDepth: Int)
        case aac(bitRate: Int)

        public var fileExtension: String {
            switch self {
            case .pcm(let fileExtension): fileExtension
            case .alac, .aac: "m4a"
            }
        }

        /// How many frames the written file may be off the plan by: none for PCM, one packet for an encoder.
        public var lengthTolerance: Int {
            switch self {
            case .pcm: 1
            case .alac: 4_096
            case .aac: 1_024
            }
        }
    }

    /// What a file was when it was read: a change to any of these means it is no longer the file that was checked.
    public struct AudioStamp: Sendable, Equatable {
        public let bytes: UInt64
        public let modified: Date
        public let fileNumber: UInt64

        public init?(of url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let bytes = (attributes[.size] as? NSNumber)?.uint64Value,
                  let modified = attributes[.modificationDate] as? Date,
                  let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            else { return nil }
            self.bytes = bytes
            self.modified = modified
            self.fileNumber = fileNumber
        }
    }

    public struct Source: Sendable, Equatable {
        public let url: URL
        /// Counted by reading to the end, not taken from the header.
        public let frames: Int
        public let sampleRate: Double
        public let channels: Int
        public let output: Output
        public let stamp: AudioStamp
        /// The picture, for a recording that has one.
        public let video: VideoTrim.Source?

        public var seconds: Double { Double(frames) / sampleRate }

        /// About how big the trimmed file will be.
        public func bytes(keeping seconds: Double) -> Int64 {
            let share = self.seconds > 0 ? max(0, min(1, seconds / self.seconds)) : 1
            if let video {
                guard video.bitRate > 0 else { return Int64(Double(stamp.bytes) * share * 1.3) + 65_536 }
                let sound: Int
                switch output {
                case .aac(let bitRate): sound = bitRate
                case .pcm, .alac: sound = video.soundBitRate
                }
                return Int64(Double(video.bitRate + sound) / 8 * seconds * 1.3) + 65_536
            }
            switch output {
            case .aac(let bitRate): return Int64(Double(bitRate) / 8 * seconds) + 65_536
            case .pcm, .alac: return Int64(Double(stamp.bytes) * share) + 65_536
            }
        }
    }

    public struct Rendered: Sendable, Equatable {
        public let url: URL
        public let frames: Int
        public let seconds: Double
    }

    /// Set from another thread to stop a read or a render between two chunks.
    public final class Stop: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: false)

        public init() {}

        public var isStopped: Bool { state.withLock { $0 } }

        public func stop() { state.withLock { $0 = true } }
    }

    static let chunkFrames = MeetingTakeMixer.chunkFrames
    /// How long the audio fades out before a middle join and back in after it, so the join doesn't click.
    static let fadeSeconds = 0.005
    /// CarbonCore's `eofErr`, which the iOS SDK doesn't declare.
    private static let endOfFile = -39
    /// How far the file's length may be from what the entry says it is.
    static let lengthSlack = 0.5

    /// Reads `media` to its end and says how it would be trimmed, or throws a ``TrimRefusal``. `duration` is the length the
    /// entry records; the file and the transcript must both agree with it to within half a second.
    public static func check(
        media: URL,
        transcript: Transcript,
        duration: Double?,
        stop: Stop = Stop(),
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Source {
        guard transcript.skippedAudio == nil else { throw TrimRefusal.skippedAudio }
        guard transcript.audioTrack == nil else { throw TrimRefusal.handPickedTrack }
        let values = try? media.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else {
            throw FileManager.default.fileExists(atPath: media.path) ? TrimRefusal.notAFile : TrimRefusal.noAudio
        }
        guard let stamp = AudioStamp(of: media) else { throw TrimRefusal.noAudio }
        let video = try await requireOneAudioTrack(media)
        let expected = duration.flatMap { $0 > 0 ? $0 : nil } ?? transcript.durationSeconds
        let spoken = transcript.segments.map { max($0.start, $0.end) }.max() ?? 0
        let source = try await offActorThrowingIO(qos: .utility) {
            try measure(media, stamp: stamp, video: video, expected: expected, spoken: spoken, stop: stop, progress: progress)
        }
        if let video, let settings = encodedSettings(source), !VideoTrim.canWrite(settings, .audio, as: video.fileType) {
            throw source.channels > 2 ? TrimRefusal.tooManyChannels : TrimRefusal.unreadable
        }
        return source
    }

    private static func measure(
        _ media: URL, stamp: AudioStamp, video: VideoTrim.Source?, expected: Double?, spoken: Double, stop: Stop,
        progress: (Double) -> Void
    ) throws -> Source {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: media) } catch { throw TrimRefusal.unreadable }
        let format = file.fileFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 0, channels > 0 else { throw TrimRefusal.unreadable }
        let output = try output(for: format, url: media, stamp: stamp, video: video, headerFrames: Int(file.length))
        let frames = try countFrames(file, stop: stop, progress: progress)
        if let video {
            let packet = max(1, Int(file.fileFormat.streamDescription.pointee.mFramesPerPacket))
            let tick = Int((rate / Double(max(1, video.soundClock))).rounded(.up))
            guard abs(frames - Int((video.soundSeconds * rate).rounded())) <= max(packet, tick) else {
                throw TrimRefusal.soundAndPictureApart
            }
        }
        let seconds = Double(frames) / rate
        guard frames > 0, abs(seconds - (expected ?? seconds)) <= lengthSlack, spoken <= seconds + lengthSlack else {
            throw TrimRefusal.readsShort
        }
        return Source(url: media, frames: frames, sampleRate: rate, channels: channels, output: output, stamp: stamp, video: video)
    }

    /// The render reads only the first audio track, so a file with more, or whose tracks won't load, is refused; a picture is checked by its own rules.
    private static func requireOneAudioTrack(_ media: URL) async throws -> VideoTrim.Source? {
        let asset = AVURLAsset(url: media)
        let video: [AVAssetTrack]
        let muxed: [AVAssetTrack]
        let audio: [AVAssetTrack]
        do {
            video = try await asset.loadTracks(withMediaType: .video)
            muxed = try await asset.loadTracks(withMediaType: .muxed)
            audio = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw VideoTrim.unopenableRefusal(fileExtension: media.pathExtension)
        }
        guard muxed.isEmpty, audio.count == 1, let sound = audio.first else { throw TrimRefusal.severalTracks }
        guard let picture = video.first else { return nil }
        return try await VideoTrim.check(media, asset: asset, video: picture, sound: sound)
    }

    /// The sound of a video always goes through an encoder, so PCM in a movie becomes ALAC, which keeps every sample.
    private static func output(
        for format: AVAudioFormat, url: URL, stamp: AudioStamp, video: VideoTrim.Source?, headerFrames: Int
    ) throws -> Output {
        let description = format.streamDescription.pointee
        switch description.mFormatID {
        case kAudioFormatLinearPCM where video != nil:
            return .alac(bitDepth: min(24, max(16, Int(description.mBitsPerChannel))))
        case kAudioFormatLinearPCM:
            let ext = url.pathExtension.lowercased()
            return .pcm(fileExtension: ["wav", "aif", "aiff", "aifc", "caf"].contains(ext) ? ext : "caf")
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            return .alac(bitDepth: losslessBitDepth(flags: description.mFormatFlags))
        default:
            guard format.channelCount <= 2 else { throw TrimRefusal.tooManyChannels }
            let seconds = Double(headerFrames) / format.sampleRate
            let average = if let video, video.soundBitRate > 0 {
                video.soundBitRate
            } else {
                seconds > 0 ? Int(Double(stamp.bytes) * 8 / seconds) : 0
            }
            guard let bitRate = nearestBitRate(to: average, offered: aacBitRates(rate: format.sampleRate, channels: format.channelCount)) else {
                return .alac(bitDepth: 16)
            }
            return .aac(bitRate: bitRate)
        }
    }

    private static func losslessBitDepth(flags: AudioFormatFlags) -> Int {
        switch flags {
        case 2: 20
        case 3: 24
        case 4: 32
        default: 16
        }
    }

    static func aacBitRates(rate: Double, channels: AVAudioChannelCount) -> [Int] {
        var description = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1_024,
            mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0
        )
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false),
              let aac = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: pcm, to: aac)
        else { return [] }
        return (converter.applicableEncodeBitRates ?? []).map(\.intValue).filter { $0 > 0 }
    }

    /// The offered rate closest to `average`, the lower one on a tie; nil when nothing is offered.
    static func nearestBitRate(to average: Int, offered: [Int]) -> Int? {
        offered.sorted().min { abs($0 - average) < abs($1 - average) }
    }

    private static func countFrames(_ file: AVAudioFile, stop: Stop, progress: (Double) -> Void) throws -> Int {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunkFrames)) else {
            throw TrimRefusal.unreadable
        }
        let header = max(1, Double(file.length))
        var frames = 0
        while try read(file, into: buffer) {
            if stop.isStopped { throw CancellationError() }
            frames += Int(buffer.frameLength)
            progress(min(1, Double(frames) / header))
        }
        return frames
    }

    /// False at the end of the file. A file that stops decoding partway is unreadable, not short.
    static func read(_ file: AVAudioFile, into buffer: AVAudioPCMBuffer) throws -> Bool {
        buffer.frameLength = 0
        do {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == endOfFile {
            return false
        } catch {
            throw TrimRefusal.unreadable
        }
        return buffer.frameLength > 0
    }

    /// Writes the recording without `plan`'s removed ranges to `folder/audio.<ext>` and reads its length back.
    public static func render(
        _ source: Source,
        plan: TrimPlan,
        into folder: URL,
        stop: Stop = Stop(),
        progress: (Double) throws -> Void = { _ in }
    ) throws -> Rendered {
        let target = folder.appendingPathComponent("audio.\(source.output.fileExtension)")
        try? FileManager.default.removeItem(at: target)
        let removed = plan.removedFrames(rate: source.sampleRate, frames: source.frames)
        try write(source, removing: removed, to: target, stop: stop, progress: progress)
        try DiskFlush.flush(target)
        return try measured(target, source: source, plan: plan)
    }

    /// Reads back the file at `url` and checks it is as long as the plan keeps, to within the output's tolerance.
    public static func measured(_ url: URL, source: Source, plan: TrimPlan) throws -> Rendered {
        let frames: Int
        do { frames = Int(try AVAudioFile(forReading: url).length) } catch { throw TrimRefusal.wrongLength }
        let removed = plan.removedFrames(rate: source.sampleRate, frames: source.frames).reduce(0) { $0 + $1.count }
        guard abs(frames - (source.frames - removed)) <= source.output.lengthTolerance else { throw TrimRefusal.wrongLength }
        return Rendered(url: url, frames: frames, seconds: Double(frames) / source.sampleRate)
    }

    /// The writer closes when this returns, so the file is whole before anything reads it back.
    private static func write(
        _ source: Source, removing removed: [Range<Int>], to target: URL, stop: Stop, progress: (Double) throws -> Void
    ) throws {
        let kept: KeptAudio
        let writer: AVAudioFile
        do {
            kept = try KeptAudio(source, removing: removed)
            writer = try self.writer(for: source, reading: kept.file, to: target)
        } catch let refusal as TrimRefusal {
            throw refusal
        } catch {
            throw TrimRefusal.unreadable
        }
        while let buffer = try kept.next(stop: stop) {
            if buffer.frameLength > 0 { try writer.write(from: buffer) }
            try progress(kept.fraction)
        }
    }

    /// Reads a recording's audio a chunk at a time and hands out what a trim keeps of each, faded at the middle joins.
    final class KeptAudio {
        let file: AVAudioFile
        private let frames: Int
        private let removed: [Range<Int>]
        private let joins: [Int]
        private let width: Int
        private let chunk: AVAudioPCMBuffer
        private let kept: AVAudioPCMBuffer
        private(set) var written = 0
        private var position = 0
        private var next = 0

        init(_ source: Source, removing removed: [Range<Int>]) throws {
            file = try AudioTrim.reader(for: source)
            let format = file.processingFormat
            guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)),
                  let kept = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames))
            else { throw TrimRefusal.unreadable }
            self.chunk = chunk
            self.kept = kept
            self.removed = removed
            frames = source.frames
            joins = AudioTrim.joins(removing: removed, frames: source.frames)
            width = max(1, Int((fadeSeconds * source.sampleRate).rounded()))
        }

        var format: AVAudioFormat { file.processingFormat }

        var fraction: Double { min(1, Double(position) / Double(max(1, frames))) }

        /// What the next chunk keeps, empty when all of it is cut, nil at the end; each call reuses the buffer the last one returned.
        func next(stop: Stop) throws -> AVAudioPCMBuffer? {
            guard try AudioTrim.read(file, into: chunk) else {
                guard position == frames else { throw TrimRefusal.readsShort }
                return nil
            }
            if stop.isStopped { throw CancellationError() }
            let end = position + Int(chunk.frameLength)
            kept.frameLength = 0
            var cursor = position
            while cursor < end {
                while next < removed.count, removed[next].upperBound <= cursor { next += 1 }
                if next < removed.count, removed[next].lowerBound <= cursor {
                    cursor = min(end, removed[next].upperBound)
                    continue
                }
                let until = next < removed.count ? min(end, removed[next].lowerBound) : end
                AudioTrim.append(chunk, from: cursor - position, count: until - cursor, to: kept)
                cursor = until
            }
            position = end
            if kept.frameLength > 0 {
                AudioTrim.fade(kept, from: written, joins: joins, width: width)
                written += Int(kept.frameLength)
            }
            return kept
        }
    }

    static func reader(for source: Source) throws -> AVAudioFile {
        let probe = try AVAudioFile(forReading: source.url)
        guard case .pcm = source.output, probe.fileFormat.commonFormat != .otherFormat else { return probe }
        return try AVAudioFile(
            forReading: source.url, commonFormat: probe.fileFormat.commonFormat, interleaved: probe.fileFormat.isInterleaved
        )
    }

    private static func writer(for source: Source, reading file: AVAudioFile, to target: URL) throws -> AVAudioFile {
        let format = file.processingFormat
        let settings = encodedSettings(source) ?? file.fileFormat.settings
        return try AVAudioFile(forWriting: target, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    /// The encoder's settings for the trimmed sound; nil for PCM, which is written in its own format.
    static func encodedSettings(_ source: Source) -> [String: Any]? {
        switch source.output {
        case .pcm:
            nil
        case .alac(let bitDepth):
            [
                AVFormatIDKey: kAudioFormatAppleLossless,
                AVSampleRateKey: source.sampleRate,
                AVNumberOfChannelsKey: source.channels,
                AVEncoderBitDepthHintKey: bitDepth,
            ]
        case .aac(let bitRate):
            [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: source.sampleRate,
                AVNumberOfChannelsKey: source.channels,
                AVEncoderBitRateKey: bitRate,
            ]
        }
    }

    /// Where kept audio meets kept audio, in frames of the trimmed file; a cut at either end leaves no join.
    static func joins(removing removed: [Range<Int>], frames: Int) -> [Int] {
        var cut = 0
        var out: [Int] = []
        for range in removed {
            if range.lowerBound > 0, range.upperBound < frames { out.append(range.lowerBound - cut) }
            cut += range.count
        }
        return out
    }

    /// Takes the gain down to nothing over `width` frames before each join and back up over `width` after it.
    static func fade(_ buffer: AVAudioPCMBuffer, from start: Int, joins: [Int], width: Int) {
        let count = Int(buffer.frameLength)
        for join in joins where join + width > start && join - width < start + count {
            for frame in max(start, join - width)..<min(start + count, join + width) {
                let gain = frame < join ? Double(join - 1 - frame) / Double(width) : Double(frame - join) / Double(width)
                scale(buffer, frame: frame - start, by: gain)
            }
        }
    }

    private static func scale(_ buffer: AVAudioPCMBuffer, frame: Int, by gain: Double) {
        let format = buffer.format
        let perFrame = format.isInterleaved ? Int(format.channelCount) : 1
        let first = frame * perFrame
        for audio in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            guard let data = audio.mData else { continue }
            switch format.commonFormat {
            case .pcmFormatFloat32:
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in first..<first + perFrame { samples[index] *= Float(gain) }
            case .pcmFormatFloat64:
                let samples = data.assumingMemoryBound(to: Double.self)
                for index in first..<first + perFrame { samples[index] *= gain }
            case .pcmFormatInt16:
                let samples = data.assumingMemoryBound(to: Int16.self)
                for index in first..<first + perFrame { samples[index] = Int16((Double(samples[index]) * gain).rounded()) }
            case .pcmFormatInt32:
                let samples = data.assumingMemoryBound(to: Int32.self)
                for index in first..<first + perFrame { samples[index] = Int32((Double(samples[index]) * gain).rounded()) }
            default:
                return
            }
        }
    }

    static func append(_ source: AVAudioPCMBuffer, from start: Int, count: Int, to target: AVAudioPCMBuffer) {
        guard count > 0 else { return }
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        let from = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(target.mutableAudioBufferList)
        let offset = Int(target.frameLength)
        for index in 0..<min(from.count, to.count) {
            guard let read = from[index].mData, let write = to[index].mData else { continue }
            memcpy(write + offset * bytesPerFrame, read + start * bytesPerFrame, count * bytesPerFrame)
        }
        target.frameLength += AVAudioFrameCount(count)
    }
}
