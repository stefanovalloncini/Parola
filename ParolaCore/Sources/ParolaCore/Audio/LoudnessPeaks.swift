import Accelerate
import AVFoundation
import Foundation
import os

/// A recording's loudness for drawing: one byte per 100 ms, the RMS level of that slice in half-decibel steps
/// (0 is −120 dBFS or quieter, 240 is full scale). An hour takes 36,000 bytes.
public struct LoudnessPeaks: Sendable, Equatable {
    public static let secondsPerLevel = 0.1

    public let levels: [UInt8]

    public init(levels: [UInt8]) {
        self.levels = levels
    }

    public static func level(decibels: Double) -> UInt8 {
        guard decibels.isFinite else { return 0 }
        return UInt8(min(max(((decibels + 120) * 2).rounded(), 0), 255))
    }

    public static func decibels(level: UInt8) -> Double {
        Double(level) / 2 - 120
    }

    public enum MeasureError: Error {
        case noSound
        case unreadable
        case timedOut
    }

    /// Reads the audio tracks a player plays of an audio file or a video container, mixed down to one channel, and measures it.
    /// The decode runs on its own thread under a deadline that scales with the file, so a read that never returns
    /// is abandoned rather than waited for. Throws when the file has no sound, cannot be decoded or times out,
    /// and `CancellationError` when the task is cancelled.
    @concurrent
    public static func measure(_ url: URL) async throws -> LoudnessPeaks {
        let asset = AVURLAsset(url: url)
        let loaded = await AsyncTimeout.run(FileReadDeadline.header) { () async -> Result<AudioTracks, any Error> in
            do {
                return .success(AudioTracks(tracks: try await heardTracks(of: asset), seconds: try await asset.load(.duration).seconds))
            } catch {
                return .failure(error)
            }
        }
        try Task.checkCancellation()
        guard let loaded else { throw MeasureError.timedOut }
        let audio = try loaded.get()
        guard !audio.tracks.isEmpty else { throw MeasureError.noSound }
        return try await bounded(deadline: FileReadDeadline.forDecoding(url, durationSeconds: audio.seconds)) { stop in
            try read(asset, tracks: audio.tracks, stop: stop)
        }
    }

    private static func heardTracks(of asset: AVURLAsset) async throws -> [AVAssetTrack] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count > 1 else { return tracks }
        var described: [AudioTrackChoice.Track] = []
        for track in tracks {
            described.append(AudioTrackChoice.Track(id: track.trackID, mediaType: .audio, isEnabled: try await track.load(.isEnabled)))
        }
        let groups = try await asset.load(.trackGroups).map { $0.trackIDs.map(\.int32Value) }
        let pick = AudioTrackChoice.playerPick(described, alternateGroups: groups)
        return tracks.filter { pick.contains($0.trackID) }
    }

    // An AVAssetTrack is immutable once loaded, and only the one read that loaded it touches it.
    private struct AudioTracks: @unchecked Sendable {
        let tracks: [AVAssetTrack]
        let seconds: Double
    }

    /// Set from another thread to end a read between two buffers.
    final class StopFlag: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: false)

        var isStopped: Bool { state.withLock { $0 } }

        func stop() { state.withLock { $0 = true } }
    }

    /// Runs a blocking read off the Swift pool and stops waiting at the deadline; a cancel or a timeout also asks
    /// the read to stop at its next buffer.
    static func bounded<Value: Sendable>(
        deadline: Duration,
        clock: any Clock<Duration> = SuspendingClock(),
        _ work: @escaping @Sendable (StopFlag) throws -> Value
    ) async throws -> Value {
        let stop = StopFlag()
        let outcome = await withTaskCancellationHandler {
            await BoundedFileRead.run(deadline: deadline, clock: clock) { Result { try work(stop) } }
        } onCancel: {
            stop.stop()
        }
        try Task.checkCancellation()
        guard case .done(let result) = outcome else {
            stop.stop()
            throw MeasureError.timedOut
        }
        return try result.get()
    }

    private static func read(_ asset: AVURLAsset, tracks: [AVAssetTrack], stop: StopFlag) throws -> LoudnessPeaks {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: measuringRate,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MeasureError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MeasureError.unreadable }
        var meter = SliceMeter(framesPerSlice: Int(measuringRate * secondsPerLevel))
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            if stop.isStopped {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            let copied = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: bytes.baseAddress!)
            }
            guard copied == kCMBlockBufferNoErr else { throw MeasureError.unreadable }
            samples.withUnsafeBufferPointer { meter.add(UnsafeBufferPointer(rebasing: $0[0..<count])) }
        }
        guard reader.status == .completed else { throw reader.error ?? MeasureError.unreadable }
        return LoudnessPeaks(levels: meter.finish())
    }

    private static let measuringRate = 16_000.0

    /// A height for each of `count` equal slices of `duration` seconds, a value per 100 ms: the slice's mean, but never
    /// under a third of its tallest value, so a short remark in a long silence still shows. An empty slice is 0.
    public static func sliceHeights(_ values: [Double], duration: Double, count: Int) -> [Double] {
        guard count > 0 else { return [] }
        guard duration.isFinite, duration > 0, !values.isEmpty else { return Array(repeating: 0, count: count) }
        let perBar = duration / Double(count) / secondsPerLevel
        let limit = Double(values.count)
        return values.withUnsafeBufferPointer { all in
            (0..<count).map { bar in
                let first = Int(min((Double(bar) * perBar + 1e-9).rounded(.down), limit))
                let end = Int(min((Double(bar + 1) * perBar - 1e-9).rounded(.up), limit))
                let upper = min(max(end, first + 1), all.count)
                guard upper > first else { return 0 }
                let slice = all[first..<upper]
                return max(slice.reduce(0, +) / Double(upper - first), (slice.max() ?? 0) / 3)
            }
        }
    }

    /// Each bar's height from 0 (silence, a dot) to 1, from the slice's heights on a decibel scale set by this
    /// file's own loud level, so a bar shows how much of its slice is talk and how loud.
    public func barHeights(count: Int, duration: Double) -> [Double] {
        let scale = LoudnessScale(levels: levels)
        let table = (0...255).map { scale.height(UInt8($0)) }
        return Self.sliceHeights(levels.map { table[Int($0)] }, duration: duration, count: count)
    }
}

/// Maps a level to a bar height: the file's 95th-percentile level of sound is full height, 40 dB under it is a dot,
/// so a cough doesn't flatten the speech and a quiet recording still shows its shape.
public struct LoudnessScale: Sendable, Equatable {
    static let audible = -70.0
    static let range = 40.0
    static let quietestTop = -55.0
    static let smallest = 0.05

    public let top: Double
    public let bottom: Double

    public init(levels: [UInt8]) {
        let floor = LoudnessPeaks.level(decibels: Self.audible)
        var counts = [Int](repeating: 0, count: 256)
        var heard = 0
        for level in levels where level > floor {
            counts[Int(level)] += 1
            heard += 1
        }
        guard heard > 0 else {
            top = .infinity
            bottom = .infinity
            return
        }
        let below = Int((Double(heard) * 0.95).rounded(.down))
        var seen = 0
        var percentile = Int(floor) + 1
        for level in Int(floor) + 1...255 {
            seen += counts[level]
            if seen > below { percentile = level; break }
        }
        top = max(LoudnessPeaks.decibels(level: UInt8(percentile)), Self.quietestTop)
        bottom = max(top - Self.range, Self.audible)
    }

    public func height(_ level: UInt8) -> Double {
        guard top.isFinite, top > bottom else { return 0 }
        let share = (LoudnessPeaks.decibels(level: level) - bottom) / (top - bottom)
        return share < Self.smallest ? 0 : min(share, 1)
    }
}

private struct SliceMeter {
    let framesPerSlice: Int
    private var squares: Float = 0
    private var frames = 0
    private var levels: [UInt8] = []

    init(framesPerSlice: Int) {
        self.framesPerSlice = framesPerSlice
    }

    mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        var start = 0
        while start < samples.count {
            let take = min(framesPerSlice - frames, samples.count - start)
            var sum: Float = 0
            vDSP_svesq(samples.baseAddress! + start, 1, &sum, vDSP_Length(take))
            squares += sum
            frames += take
            start += take
            if frames == framesPerSlice { close() }
        }
    }

    mutating func finish() -> [UInt8] {
        if frames * 4 >= framesPerSlice { close() }
        return levels
    }

    private mutating func close() {
        let rms = (squares / Float(max(frames, 1))).squareRoot()
        levels.append(rms > 0 ? LoudnessPeaks.level(decibels: 20 * Double(log10(rms))) : 0)
        squares = 0
        frames = 0
    }
}
