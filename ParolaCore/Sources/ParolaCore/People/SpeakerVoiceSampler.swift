import AVFoundation
import Foundation

/// Which channel of the stored audio a speaker is heard on: the whole mix, or one side of a two-channel meeting.
public enum VoiceChannel: Sendable, Hashable {
    case mixed
    case left
    case right
}

/// Takes one voice sample of a speaker from an entry's stored audio: up to six stretches of that speaker alone,
/// decoded one range at a time under a deadline, each heard through the speaker model, averaged into one voice.
/// Gives nil when the speaker has too little speech, when the audio can't be read or the model fails, or when the
/// task is cancelled.
public struct SpeakerVoiceSampler: Sendable {
    public typealias Embed = @Sendable ([Float]) async throws -> [Float]
    typealias ReadRange = @Sendable (Range<Double>, LoudnessPeaks.StopFlag) throws -> [Float]
    typealias Open = @Sendable (URL, VoiceChannel) async throws -> ReadRange

    public static let maximumStretches = 6
    static let shortestStretch = 2.0
    static let longestStretch = 10.0
    static let sampleRate = 16_000.0

    let settings: VoiceMatching
    let embed: Embed
    let begin: @Sendable () async -> Void
    let end: @Sendable () async -> Void
    let open: Open
    let clock: any Clock<Duration>
    let ffmpegPath: @Sendable () -> String?

    /// A sampler that hears voices through the speaker model Parola keeps loaded for live takes.
    public init(settings: VoiceMatching = .standard) {
        self.init(
            settings: settings,
            embed: { samples in try await SpeakerLabelerModels.shared.embed(samples[...]) },
            begin: { await SpeakerLabelerModels.shared.beginTake() },
            end: { await SpeakerLabelerModels.shared.endTake() }
        )
    }

    init(
        settings: VoiceMatching = .standard,
        embed: @escaping Embed,
        begin: @escaping @Sendable () async -> Void = {},
        end: @escaping @Sendable () async -> Void = {},
        open: @escaping Open = SpeakerVoiceSampler.openFile,
        clock: any Clock<Duration> = SuspendingClock(),
        ffmpegPath: @escaping @Sendable () -> String? = SpeakerVoiceSampler.defaultFFmpegPath
    ) {
        self.settings = settings
        self.embed = embed
        self.begin = begin
        self.end = end
        self.open = open
        self.clock = clock
        self.ffmpegPath = ffmpegPath
    }

    /// Whether the speaker model is on disk. Never downloads.
    public static func modelInstalled(store: ModelStore = .shared) -> Bool {
        IncrementalSpeakerLabeler.modelsInstalled(store: store)
    }

    /// Fetches the speaker model when it isn't on disk, refused by the download policy or a disk without room.
    public static func downloadModel(store: ModelStore = .shared) async throws {
        try await IncrementalSpeakerLabeler.downloadModels(store: store)
    }

    /// Keeps the speaker model loaded until `endBatch`, for a run over many entries.
    public func beginBatch() async { await begin() }

    public func endBatch() async { await end() }

    public func sample(
        speaker: String,
        in transcript: Transcript,
        audioURL: URL,
        channel: VoiceChannel,
        entryID: String,
        source: VoiceSource,
        date: Date = Date()
    ) async -> VoiceSample? {
        let ranges = Self.stretches(for: speaker, in: transcript)
        guard ranges.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= settings.minimumSpeechSeconds else { return nil }
        guard !Task.isCancelled else { return nil }
        do {
            guard let readable = try await openableURL(audioURL) else { return nil }
            defer { if readable != audioURL { Self.discard(readable) } }
            await begin()
            let heard = await hear(ranges, in: readable, channel: channel)
            await end()
            guard let heard = try heard.get(), heard.seconds >= settings.minimumSpeechSeconds else { return nil }
            return VoiceSample(
                embedding: heard.embedding, seconds: heard.seconds, entryID: entryID, speaker: speaker,
                source: source, date: date
            )
        } catch is CancellationError {
            return nil
        } catch {
            ParolaLog.notice(.models, "voice sample failed", [.error: .error(error), .count: .int(ranges.count)])
            return nil
        }
    }

    private func hear(
        _ ranges: [Range<Double>], in url: URL, channel: VoiceChannel
    ) async -> Result<(embedding: [Float], seconds: Double)?, any Error> {
        do {
            let read = try await open(url, channel)
            var sum = [Float](repeating: 0, count: VoiceSample.dimension)
            var seconds = 0.0
            for range in ranges {
                try Task.checkCancellation()
                let deadline = FileReadDeadline.forDecoding(url, durationSeconds: range.upperBound - range.lowerBound)
                let samples = try await LoudnessPeaks.bounded(deadline: deadline, clock: clock) { stop in
                    try read(range, stop)
                }
                guard Double(samples.count) >= Self.shortestStretch * Self.sampleRate * 0.9 else { continue }
                let window = Array(samples.prefix(Int(Self.longestStretch * Self.sampleRate)))
                let embedding = try await embed(window)
                try Task.checkCancellation()
                guard embedding.count == VoiceSample.dimension, embedding.allSatisfy(\.isFinite) else {
                    throw LoudnessPeaks.MeasureError.unreadable
                }
                for index in sum.indices { sum[index] += embedding[index] }
                seconds += Double(window.count) / Self.sampleRate
            }
            let norm = sum.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0 else { return .success(nil) }
            return .success((sum.map { $0 / norm }, seconds))
        } catch {
            return .failure(error)
        }
    }

    private func openableURL(_ url: URL) async throws -> URL? {
        #if os(macOS)
        guard MediaConversion.needsConversion(url) else { return url }
        return try await MediaConversion.openableCopy(of: url, ffmpeg: ffmpegPath(), clock: clock)
        #else
        let kind = MediaFileKind(url: url)
        return kind.isMedia && !MediaFileKind.isOpenableByMacOS(name: url.lastPathComponent) ? nil : url
        #endif
    }

    private static func discard(_ url: URL) {
        #if os(macOS)
        MediaConversion.discard(url)
        #endif
    }

    @Sendable static func defaultFFmpegPath() -> String? {
        #if os(macOS)
        MediaConversion.ffmpegPath()
        #else
        nil
        #endif
    }
}

// MARK: - Stretches

extension SpeakerVoiceSampler {
    /// Up to six stretches of 2 to 10 s where only `speaker` talks, longest first but one per part of the recording
    /// before a second from the same part, returned in time order.
    static func stretches(
        for speaker: String, in transcript: Transcript, limit: Int = maximumStretches
    ) -> [Range<Double>] {
        let own = transcript.segments.filter { $0.speaker == speaker }
        guard let first = own.first?.start, let last = own.map(\.end).max(), last > first else { return [] }
        var others: [Range<Double>] = []
        for segment in transcript.segments {
            if let other = segment.speaker, other != speaker, segment.end > segment.start {
                others.append(segment.start..<segment.end)
            }
            for word in segment.words ?? [] where word.speaker != nil && word.speaker != speaker && word.end > word.start {
                others.append(word.start..<word.end)
            }
        }
        let pieces = own.flatMap { spokenRuns(of: $0, speaker: speaker) }
            .flatMap { subtract(others, from: $0) }
            .flatMap(chunked)
            .sorted { length($0) == length($1) ? $0.lowerBound < $1.lowerBound : length($0) > length($1) }
        let span = last - first
        func part(_ range: Range<Double>) -> Int {
            min(limit - 1, Int((range.lowerBound - first) / span * Double(limit)))
        }
        var picked: [Range<Double>] = []
        var usedParts = Set<Int>()
        for piece in pieces where picked.count < limit && usedParts.insert(part(piece)).inserted {
            picked.append(piece)
        }
        for piece in pieces where picked.count < limit && !picked.contains(piece) {
            picked.append(piece)
        }
        return picked.sorted { $0.lowerBound < $1.lowerBound }
    }

    private static func spokenRuns(of segment: TranscriptSegment, speaker: String) -> [Range<Double>] {
        guard let words = segment.words, !words.isEmpty else {
            return segment.end > segment.start ? [segment.start..<segment.end] : []
        }
        var runs: [Range<Double>] = []
        var start: Double?
        var end = 0.0
        for word in words {
            if word.speaker == nil || word.speaker == speaker {
                if start == nil { start = word.start }
                end = max(end, word.end)
            } else if let open = start {
                if end > open { runs.append(open..<end) }
                start = nil
            }
        }
        if let open = start, end > open { runs.append(open..<end) }
        return runs
    }

    private static func subtract(_ others: [Range<Double>], from range: Range<Double>) -> [Range<Double>] {
        var remaining = [range]
        for other in others where other.overlaps(range) {
            remaining = remaining.flatMap { piece -> [Range<Double>] in
                guard other.overlaps(piece) else { return [piece] }
                var kept: [Range<Double>] = []
                if other.lowerBound > piece.lowerBound { kept.append(piece.lowerBound..<other.lowerBound) }
                if other.upperBound < piece.upperBound { kept.append(other.upperBound..<piece.upperBound) }
                return kept
            }
        }
        return remaining
    }

    private static func chunked(_ range: Range<Double>) -> [Range<Double>] {
        var pieces: [Range<Double>] = []
        var start = range.lowerBound
        while range.upperBound - start >= shortestStretch {
            let end = min(start + longestStretch, range.upperBound)
            pieces.append(start..<end)
            start = end
        }
        return pieces
    }

    private static func length(_ range: Range<Double>) -> Double {
        range.upperBound - range.lowerBound
    }
}

// MARK: - Decoding

extension SpeakerVoiceSampler {
    // An AVAssetTrack is immutable once loaded, and only the reads of this one sampler call touch it.
    private struct AudioTracks: @unchecked Sendable {
        let asset: AVURLAsset
        let tracks: [AVAssetTrack]
    }

    /// Loads the file's audio tracks under the header deadline and returns a reader of 16 kHz mono ranges.
    @Sendable static func openFile(_ url: URL, channel: VoiceChannel) async throws -> ReadRange {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(FileReadDeadline.header) { () async -> Result<AudioTracks, any Error> in
            do {
                return .success(AudioTracks(asset: asset, tracks: try await asset.loadTracks(withMediaType: .audio)))
            } catch {
                return .failure(error)
            }
        }
        try Task.checkCancellation()
        guard let loaded else { throw LoudnessPeaks.MeasureError.timedOut }
        let audio = try loaded.get()
        guard !audio.tracks.isEmpty else { throw LoudnessPeaks.MeasureError.noSound }
        return { range, stop in try decode(audio, range: range, channel: channel, stop: stop) }
    }

    private static func decode(
        _ audio: AudioTracks, range: Range<Double>, channel: VoiceChannel, stop: LoudnessPeaks.StopFlag
    ) throws -> [Float] {
        let reader = try AVAssetReader(asset: audio.asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: range.lowerBound, preferredTimescale: 48_000),
            duration: CMTime(seconds: range.upperBound - range.lowerBound, preferredTimescale: 48_000)
        )
        let channels = channel == .mixed ? 1 : 2
        let output = AVAssetReaderAudioMixOutput(audioTracks: audio.tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: channels,
            AVSampleRateKey: sampleRate,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LoudnessPeaks.MeasureError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LoudnessPeaks.MeasureError.unreadable }
        let pick = channel == .right ? 1 : 0
        let limit = Int(longestStretch * sampleRate)
        var samples: [Float] = []
        samples.reserveCapacity(limit)
        var buffer: [Float] = []
        while samples.count < limit, let sampleBuffer = output.copyNextSampleBuffer() {
            if stop.isStopped {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if buffer.count < count { buffer = [Float](repeating: 0, count: count) }
            let copied = buffer.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!
                )
            }
            guard copied == kCMBlockBufferNoErr else { throw LoudnessPeaks.MeasureError.unreadable }
            for frame in stride(from: pick, to: count, by: channels) { samples.append(buffer[frame]) }
        }
        if samples.count >= limit {
            reader.cancelReading()
        } else if reader.status != .completed {
            throw reader.error ?? LoudnessPeaks.MeasureError.unreadable
        }
        return Array(samples.prefix(limit))
    }
}
