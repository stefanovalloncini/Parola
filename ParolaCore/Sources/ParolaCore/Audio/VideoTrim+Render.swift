import AVFoundation
import Foundation

extension VideoTrim {
    /// Where a plan cuts the picture and where each kept frame lands, in ticks of the track's timescale. A frame a cut
    /// starts or ends inside is kept for the part of it that is kept, so it shows up to the cut and again after the join.
    struct Cuts: Sendable, Equatable {
        /// The indexes of the frames that keep any part of their time, in order.
        let kept: [Int]
        /// Where each kept frame starts after the cuts.
        let starts: [Int64]
        /// How long each kept frame is shown after the cuts: the parts of its own time that no cut takes.
        let lengths: [Int64]
        /// Each run of kept frames, as it sits in the source.
        let parts: [Range<Int64>]
        /// What the cut at the very start removes, 0 when there is none.
        let leading: Int64
        /// Where the last kept frame ends after the cuts.
        let end: Int64

        var count: Int { kept.count }
    }

    /// The plan's cuts on the picture's ticks, the bounds rounded to the nearest tick as the plan was made.
    static func cuts(of frames: VideoFrames, plan: TrimPlan) -> Cuts {
        let removed = plan.removed.compactMap { range -> Range<Int64>? in
            let lower = range.lowerBound <= 0 ? 0 : frames.ticks(range.lowerBound)
            let upper = range.upperBound >= plan.duration ? Int64.max : frames.ticks(range.upperBound)
            return lower < upper ? lower..<upper : nil
        }
        var kept: [Int] = []
        var starts: [Int64] = []
        var lengths: [Int64] = []
        var parts: [Range<Int64>] = []
        var shift: Int64 = 0
        var passed = 0
        for (index, start) in frames.starts.enumerated() {
            let stop = start + frames.duration(of: index)
            guard let part = keptPart(of: start..<stop, removed: removed, from: passed) else { continue }
            let (first, length) = part
            while passed < removed.count, removed[passed].upperBound <= first {
                shift += removed[passed].upperBound - removed[passed].lowerBound
                passed += 1
            }
            if let last = kept.last, last == index - 1, let run = parts.last {
                parts[parts.count - 1] = run.lowerBound..<stop
            } else {
                parts.append(start..<stop)
            }
            kept.append(index)
            starts.append(first - shift)
            lengths.append(length)
        }
        let leading = removed.first.map { $0.lowerBound == 0 && $0.upperBound != Int64.max ? $0.upperBound : 0 } ?? 0
        let end = starts.last.map { $0 + lengths[lengths.count - 1] } ?? 0
        return Cuts(kept: kept, starts: starts, lengths: lengths, parts: parts, leading: leading, end: end)
    }

    /// Where the kept part of a frame's time begins and how long it is in all; nil when the cuts take all of it.
    private static func keptPart(of span: Range<Int64>, removed: [Range<Int64>], from passed: Int) -> (Int64, Int64)? {
        var cursor = span.lowerBound
        var cut = passed
        var first: Int64?
        var length: Int64 = 0
        while cursor < span.upperBound {
            while cut < removed.count, removed[cut].upperBound <= cursor { cut += 1 }
            if cut < removed.count, removed[cut].lowerBound <= cursor {
                cursor = min(span.upperBound, removed[cut].upperBound)
                continue
            }
            let until = cut < removed.count ? min(span.upperBound, removed[cut].lowerBound) : span.upperBound
            if first == nil { first = cursor }
            length += until - cursor
            cursor = until
        }
        guard let first, length > 0 else { return nil }
        return (first, length)
    }

    /// Writes the recording without `plan`'s removed ranges to `folder/audio.<ext>`, in the source's container: the kept
    /// frames decoded and encoded again in the source's codec and at its rate, the kept sound encoded once by the same
    /// writer. Stops between two frames when `stop` is set; whatever way it ends early, nothing is left in `folder`.
    public static func render(
        _ source: AudioTrim.Source,
        plan: TrimPlan,
        into folder: URL,
        stop: AudioTrim.Stop = AudioTrim.Stop(),
        progress: @escaping @Sendable (Double) throws -> Void = { _ in }
    ) async throws -> AudioTrim.Rendered {
        guard let video = source.video else { throw TrimRefusal.unreadable }
        let target = folder.appendingPathComponent("audio.\(video.fileExtension)")
        try? FileManager.default.removeItem(at: target)
        let cuts = cuts(of: video.frames, plan: plan)
        let loaded = try await load(source.url)
        try await offActorThrowingIO(qos: .utility) {
            try write(loaded, source: source, video: video, plan: plan, cuts: cuts, to: target, stop: stop, progress: progress)
        }
        do {
            try DiskFlush.flush(target)
            return try await measured(target, source: source, plan: plan)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private static func load(_ url: URL) async throws -> LoadedPicture {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TrimRefusal.unreadable }
            let metadata = try await asset.load(.metadata)
            for item in metadata { _ = try? await item.load(.value) }
            return LoadedPicture(asset: asset, track: track, metadata: metadata)
        } catch let refusal as TrimRefusal {
            throw refusal
        } catch {
            throw TrimRefusal.unreadable
        }
    }

    /// One loop feeds whichever input is ready, so neither waits on the other while that one is full.
    private static func write(
        _ loaded: LoadedPicture, source: AudioTrim.Source, video: Source, plan: TrimPlan, cuts: Cuts, to target: URL,
        stop: AudioTrim.Stop, progress: (Double) throws -> Void
    ) throws {
        guard let soundSettings = AudioTrim.encodedSettings(source) else { throw TrimRefusal.unreadable }
        let writer = try AVAssetWriter(outputURL: target, fileType: video.fileType)
        writer.metadata = loaded.metadata
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: pictureSettings(video))
        picture.transform = video.transform
        picture.mediaTimeScale = video.frames.timescale
        picture.expectsMediaDataInRealTime = false
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: soundSettings)
        sound.expectsMediaDataInRealTime = false
        if let language = video.soundLanguage { sound.languageCode = language }
        guard writer.canAdd(picture), writer.canAdd(sound) else { throw TrimRefusal.videoCodec }
        writer.add(picture)
        writer.add(sound)
        let clock = timecode(video, plan: plan, cuts: cuts)
        if let clock, writer.canAdd(clock.input),
           picture.canAddTrackAssociation(withTrackOf: clock.input, type: AVAssetTrack.AssociationType.timecode.rawValue) {
            writer.add(clock.input)
            picture.addTrackAssociation(withTrackOf: clock.input, type: AVAssetTrack.AssociationType.timecode.rawValue)
        }
        let pictures = Pictures(loaded, frames: video.frames, cuts: cuts, outputSettings: readerSettings(video))
        let kept: AudioTrim.KeptAudio
        do {
            kept = try AudioTrim.KeptAudio(source, removing: plan.removedFrames(rate: source.sampleRate, frames: source.frames))
        } catch let refusal as TrimRefusal {
            throw refusal
        } catch {
            throw TrimRefusal.unreadable
        }
        guard writer.startWriting() else { throw writer.error ?? TrimRefusal.unreadable }
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: target)
            }
        }
        writer.startSession(atSourceTime: .zero)
        if let clock, writer.inputs.contains(clock.input) {
            try wait(for: clock.input, in: writer, stop: stop)
            guard clock.input.append(clock.sample) else { throw writer.error ?? TrimRefusal.unreadable }
            clock.input.markAsFinished()
        }
        var pictureDone = false
        var soundDone = false
        var shown = -1
        while !pictureDone || !soundDone {
            if stop.isStopped { throw CancellationError() }
            var moved = false
            if !pictureDone, picture.isReadyForMoreMediaData {
                if let frame = try pictures.next() {
                    guard picture.append(frame) else { throw writer.error ?? TrimRefusal.unreadablePicture }
                } else {
                    picture.markAsFinished()
                    pictureDone = true
                }
                moved = true
            }
            if !soundDone, sound.isReadyForMoreMediaData {
                if let chunk = try nextSound(kept, rate: source.sampleRate, stop: stop) {
                    guard sound.append(chunk) else { throw writer.error ?? TrimRefusal.unreadable }
                } else {
                    sound.markAsFinished()
                    soundDone = true
                }
                moved = true
            }
            if writer.status == .failed { throw writer.error ?? TrimRefusal.unreadable }
            let permille = pictures.written * 1_000 / max(1, cuts.count)
            if permille != shown {
                shown = permille
                try progress(Double(permille) / 1_000)
            }
            if !moved { usleep(500) }
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? TrimRefusal.unreadable }
        finished = true
    }

    private static func wait(for input: AVAssetWriterInput, in writer: AVAssetWriter, stop: AudioTrim.Stop) throws {
        while !input.isReadyForMoreMediaData {
            if stop.isStopped { throw CancellationError() }
            if writer.status == .failed { throw writer.error ?? TrimRefusal.unreadable }
            usleep(500)
        }
    }

    /// The next kept stretch of sound as a sample buffer timed from the start of the trimmed recording; nil at the end.
    private static func nextSound(_ kept: AudioTrim.KeptAudio, rate: Double, stop: AudioTrim.Stop) throws -> CMSampleBuffer? {
        while let buffer = try kept.next(stop: stop) {
            guard buffer.frameLength > 0 else { continue }
            let first = kept.written - Int(buffer.frameLength)
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: CMTimeScale(rate)),
                decodeTimeStamp: .invalid
            )
            var sample: CMSampleBuffer?
            guard CMSampleBufferCreate(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                sampleBufferOut: &sample
            ) == noErr, let sample,
                CMSampleBufferSetDataBufferFromAudioBufferList(
                    sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList
                ) == noErr
            else { throw TrimRefusal.unreadable }
            return sample
        }
        return nil
    }

    private static func readerSettings(_ video: Source) -> [String: Any] {
        let format: OSType = switch (video.codec, video.fullRange) {
        case (.hevc10, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (.hevc10, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (_, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case (_, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        return [kCVPixelBufferPixelFormatTypeKey as String: format]
    }

    /// A new timecode track for a cut at the ends only: the old first frame moved on by the frames cut from the start.
    private static func timecode(_ video: Source, plan: TrimPlan, cuts: Cuts) -> (input: AVAssetWriterInput, sample: CMSampleBuffer)? {
        guard video.fileType == .mov, plan.cutsOnlyTheEnds, let clock = video.timecode, clock.frameDuration.seconds > 0 else { return nil }
        var format: CMTimeCodeFormatDescription?
        CMTimeCodeFormatDescriptionCreate(
            allocator: nil, timeCodeFormatType: clock.subtype, frameDuration: clock.frameDuration, frameQuanta: clock.quanta,
            flags: clock.flags, extensions: nil, formatDescriptionOut: &format
        )
        let skipped = Int64((video.frames.seconds(cuts.leading) / clock.frameDuration.seconds).rounded())
        let value = UInt64(bitPattern: clock.start + skipped)
        let width = clock.subtype == kCMTimeCodeFormatType_TimeCode64 ? 8 : 4
        let bytes = (0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        var block: CMBlockBuffer?
        guard let format,
              CMBlockBufferCreateWithMemoryBlock(
                  allocator: nil, memoryBlock: nil, blockLength: width, blockAllocator: nil, customBlockSource: nil,
                  offsetToData: 0, dataLength: width, flags: 0, blockBufferOut: &block
              ) == kCMBlockBufferNoErr, let block,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: width) == kCMBlockBufferNoErr
        else { return nil }
        var timing = CMSampleTimingInfo(duration: video.frames.time(cuts.end), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = width
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        return (AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: format), sample)
    }

    /// Reads back a rendered movie: one picture and one sound track, exactly the kept frames with no hidden samples, the
    /// picture ending where the cuts say, and the sound as long as the plan keeps.
    @concurrent
    public static func measured(_ url: URL, source: AudioTrim.Source, plan: TrimPlan) async throws -> AudioTrim.Rendered {
        guard let video = source.video else { return try AudioTrim.measured(url, source: source, plan: plan) }
        let cuts = cuts(of: video.frames, plan: plan)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let frames: VideoFrames
        let duration: CMTime
        do {
            let pictures = try await asset.loadTracks(withMediaType: .video)
            let sounds = try await asset.loadTracks(withMediaType: .audio)
            guard pictures.count == 1, sounds.count == 1 else { throw TrimRefusal.wrongLength }
            frames = try await VideoFrames.load(pictures[0])
            duration = try await asset.load(.duration)
        } catch {
            throw TrimRefusal.wrongLength
        }
        let frameLength = frames.count > 0 ? frames.seconds(frames.duration(of: frames.count - 1)) : 0
        guard frames.stored == frames.count, frames.count == cuts.count,
              abs(frames.seconds(frames.end) - video.frames.seconds(cuts.end)) <= frameLength + 1e-6
        else { throw TrimRefusal.wrongLength }
        let sound = try AudioTrim.measured(url, source: source, plan: plan)
        return AudioTrim.Rendered(url: url, frames: sound.frames, seconds: duration.seconds)
    }
}

/// A file's picture track and metadata: immutable once loaded, and only the render that loaded them reads them.
private struct LoadedPicture: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let metadata: [AVMetadataItem]
}

/// Decodes the kept parts one reader at a time and hands out each kept frame retimed; a frame that won't decode or goes missing stops it.
private final class Pictures {
    private let loaded: LoadedPicture
    private let frames: VideoFrames
    private let cuts: VideoTrim.Cuts
    private let outputSettings: [String: Any]
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var part = -1
    private var position = 0
    private var partEnd = 0
    private(set) var written = 0

    init(_ loaded: LoadedPicture, frames: VideoFrames, cuts: VideoTrim.Cuts, outputSettings: [String: Any]) {
        self.loaded = loaded
        self.frames = frames
        self.cuts = cuts
        self.outputSettings = outputSettings
    }

    deinit {
        reader?.cancelReading()
    }

    /// The next kept frame, or nil once every part is read.
    func next() throws -> CMSampleBuffer? {
        while true {
            if let output, let sample = output.copyNextSampleBuffer() {
                if let frame = try retimed(sample) { return frame }
                continue
            }
            if let reader {
                guard reader.status == .completed, position == partEnd else {
                    reader.cancelReading()
                    throw TrimRefusal.unreadablePicture
                }
            }
            part += 1
            guard part < cuts.parts.count else {
                reader = nil
                output = nil
                return nil
            }
            try open(cuts.parts[part])
            partEnd = position + run(from: position)
        }
    }

    /// How many kept frames follow `start` without a gap in the source.
    private func run(from start: Int) -> Int {
        var end = start + 1
        while end < cuts.kept.count, cuts.kept[end] == cuts.kept[end - 1] + 1 { end += 1 }
        return end - start
    }

    private func open(_ range: Range<Int64>) throws {
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: loaded.asset) } catch { throw TrimRefusal.unreadablePicture }
        reader.timeRange = CMTimeRange(start: frames.time(range.lowerBound), end: frames.time(range.upperBound))
        let output = AVAssetReaderTrackOutput(track: loaded.track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TrimRefusal.unreadablePicture }
        reader.add(output)
        guard reader.startReading() else { throw TrimRefusal.unreadablePicture }
        self.reader = reader
        self.output = output
    }

    /// Nil for a frame outside the part the reader hands over too; a kept frame skipped over is a frame that went missing.
    private func retimed(_ sample: CMSampleBuffer) throws -> CMSampleBuffer? {
        guard CMSampleBufferGetImageBuffer(sample) != nil, position < partEnd else { return nil }
        let shown = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: frames.timescale, method: .roundHalfAwayFromZero)
        guard let index = frames.index(near: shown.value), index >= cuts.kept[position] else { return nil }
        guard index == cuts.kept[position] else { throw TrimRefusal.unreadablePicture }
        var timing = CMSampleTimingInfo(
            duration: frames.time(cuts.lengths[position]), presentationTimeStamp: frames.time(cuts.starts[position]),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy
        ) == noErr, let copy else { throw TrimRefusal.unreadablePicture }
        position += 1
        written += 1
        return copy
    }
}
