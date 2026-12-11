import AVFoundation
import Foundation

/// When each frame of a video track is shown, in ticks of the track's own timescale on the movie's timeline, and where
/// the last one ends. A trim cuts the picture, the sound and the transcript at the same tick, inside a frame if that is
/// where the cut falls.
public struct VideoFrames: Sendable, Equatable {
    public let timescale: Int32
    /// The shown frames' starts, in order.
    public let starts: [Int64]
    public let end: Int64
    /// Every sample the file stores for the track, shown or not.
    public let stored: Int

    public init(timescale: Int32, starts: [Int64], end: Int64, stored: Int? = nil) {
        self.timescale = max(1, timescale)
        self.starts = starts
        self.end = max(end, starts.last ?? end)
        self.stored = stored ?? starts.count
    }

    public var count: Int { starts.count }

    public func seconds(_ ticks: Int64) -> Double {
        Double(ticks) / Double(timescale)
    }

    public func time(_ ticks: Int64) -> CMTime {
        CMTime(value: ticks, timescale: timescale)
    }

    /// How long frame `index` is shown: to the next frame's start, or to the end for the last.
    public func duration(of index: Int) -> Int64 {
        (index + 1 < starts.count ? starts[index + 1] : end) - starts[index]
    }

    /// The index of the frame that starts nearest `ticks`, when one starts within half its own length of it.
    public func index(near ticks: Int64) -> Int? {
        guard !starts.isEmpty else { return nil }
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < ticks { low = middle + 1 } else { high = middle }
        }
        let candidates = [low - 1, low].filter { starts.indices.contains($0) }
        guard let nearest = candidates.min(by: { abs(starts[$0] - ticks) < abs(starts[$1] - ticks) }) else { return nil }
        return 2 * abs(starts[nearest] - ticks) <= max(1, duration(of: nearest)) ? nearest : nil
    }

    /// The tick nearest `seconds`, on the track's own clock.
    public func ticks(_ seconds: Double) -> Int64 {
        Int64((seconds * Double(timescale)).rounded())
    }

    /// `ranges`, in seconds, with each bound on the track's nearest tick, so the sound and the picture are cut at the
    /// same instant; a cut may fall inside a frame. A bound at 0 stays 0, and a range that reaches `length` runs to the
    /// end of the recording.
    public func onTicks(_ ranges: [Range<Double>], length: Double) -> [Range<Double>] {
        ranges.compactMap { range in
            guard !range.lowerBound.isNaN, !range.upperBound.isNaN else { return nil }
            let lower = range.lowerBound <= 0 ? 0 : seconds(ticks(range.lowerBound))
            let upper = range.upperBound >= length ? Double.infinity : seconds(ticks(range.upperBound))
            return lower < upper ? lower..<upper : nil
        }
    }

    /// Reads the frame times of the first video track of the file at `url` from its sample table, without decoding.
    @concurrent
    public static func load(_ url: URL) async throws -> VideoFrames? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        return try await load(track)
    }

    static func load(_ track: AVAssetTrack) async throws -> VideoFrames {
        let (timescale, segments) = try await track.load(.naturalTimeScale, .segments)
        var samples: [(start: CMTime, duration: CMTime)] = []
        if let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() {
            repeat {
                samples.append((cursor.presentationTimeStamp, cursor.currentSampleDuration))
            } while cursor.stepInDecodeOrder(byCount: 1) == 1
        }
        samples.sort { CMTimeCompare($0.start, $1.start) < 0 }
        var starts: [Int64] = []
        var end: Int64 = 0
        for segment in segments where !segment.isEmpty {
            let map = segment.timeMapping
            let sourceEnd = CMTimeRangeGetEnd(map.source)
            for sample in samples where CMTimeCompare(CMTimeAdd(sample.start, sample.duration), map.source.start) > 0
                && CMTimeCompare(sample.start, sourceEnd) < 0 {
                let shown = moved(CMTimeMaximum(sample.start, map.source.start), by: map)
                starts.append(ticks(shown, timescale: timescale))
                let stops = CMTimeMinimum(moved(CMTimeAdd(sample.start, sample.duration), by: map), CMTimeRangeGetEnd(map.target))
                end = max(end, ticks(stops, timescale: timescale))
            }
        }
        starts.sort()
        return VideoFrames(timescale: timescale, starts: starts, end: end, stored: samples.count)
    }

    /// Where a media time lands on the movie's timeline through one edit, scaled when the edit plays faster or slower.
    private static func moved(_ time: CMTime, by map: CMTimeMapping) -> CMTime {
        let offset = CMTimeSubtract(time, map.source.start)
        let scaled = CMTimeCompare(map.source.duration, map.target.duration) == 0 || map.source.duration.seconds <= 0
            ? offset
            : CMTimeMultiplyByFloat64(offset, multiplier: map.target.duration.seconds / map.source.duration.seconds)
        return CMTimeAdd(map.target.start, scaled)
    }

    private static func ticks(_ time: CMTime, timescale: Int32) -> Int64 {
        CMTimeConvertScale(time, timescale: timescale, method: .roundHalfAwayFromZero).value
    }
}
