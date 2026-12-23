import Foundation

/// The parts of a recording a trim removes, in seconds of the recording as it is, rounded to whole frames, sorted and
/// merged, and how a time before the trim maps onto the trimmed recording. Ranges are half-open: a moment at the end of a
/// removed range is kept, at the point the cut joins.
public struct TrimPlan: Sendable, Equatable {
    public enum Position: Sendable, Equatable {
        case kept(Double)
        /// Inside a removed range; `at` is where that range's join lands in the trimmed recording.
        case cut(at: Double)

        public var time: Double {
            switch self {
            case .kept(let time), .cut(at: let time): time
            }
        }
    }

    public static let shortestKept = 1.0

    public let duration: Double
    public let sampleRate: Double
    public let removed: [Range<Double>]

    /// Nil when nothing would be removed, or less than `shortestKept` would be left. A range that reaches the end runs
    /// to `duration`, whatever its upper bound.
    public init?(removing ranges: [Range<Double>], duration: Double, sampleRate: Double) {
        guard duration.isFinite, duration > 0, sampleRate.isFinite, sampleRate > 0 else { return nil }
        let clamped = ranges.compactMap { range -> Range<Double>? in
            guard !range.lowerBound.isNaN, !range.upperBound.isNaN else { return nil }
            let lower = min(Self.frame(max(0, range.lowerBound), rate: sampleRate), duration)
            let upper = range.upperBound >= duration ? duration : min(Self.frame(range.upperBound, rate: sampleRate), duration)
            guard lower < upper else { return nil }
            return lower..<upper
        }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Double>] = []
        for range in clamped {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        guard !merged.isEmpty else { return nil }
        let removedSeconds = merged.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        guard duration - removedSeconds >= Self.shortestKept else { return nil }
        self.duration = duration
        self.sampleRate = sampleRate
        self.removed = merged
    }

    private static func frame(_ seconds: Double, rate: Double) -> Double {
        (seconds * rate).rounded() / rate
    }

    public var removedSeconds: Double {
        removed.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    public var keptDuration: Double { max(0, duration - removedSeconds) }

    public var kept: [Range<Double>] {
        var out: [Range<Double>] = []
        var from = 0.0
        for range in removed {
            if range.lowerBound > from { out.append(from..<range.lowerBound) }
            from = range.upperBound
        }
        if from < duration { out.append(from..<duration) }
        return out
    }

    /// The removed ranges as frame ranges at `rate`, the last one running to `frames` when it reaches the end.
    public func removedFrames(rate: Double, frames: Int) -> [Range<Int>] {
        removed.compactMap { range in
            let lower = min(frames, Int((range.lowerBound * rate).rounded()))
            let upper = reachesEnd(range) ? frames : min(frames, Int((range.upperBound * rate).rounded()))
            return lower < upper ? lower..<upper : nil
        }
    }

    /// Whether the plan removes anything after the start, so a time from the start of the recording no longer counts from the same place.
    public var cutsOnlyTheEnds: Bool {
        removed.allSatisfy { $0.lowerBound <= 0 || reachesEnd($0) }
    }

    public var leadingCut: Double {
        guard let first = removed.first, first.lowerBound <= 0 else { return 0 }
        return first.upperBound
    }

    private func reachesEnd(_ range: Range<Double>) -> Bool {
        range.upperBound >= duration
    }

    public func position(of time: Double) -> Position {
        var shift = 0.0
        for range in removed {
            let upper = reachesEnd(range) ? .infinity : range.upperBound
            if time >= upper {
                shift += range.upperBound - range.lowerBound
            } else if time >= range.lowerBound {
                return .cut(at: clamp(range.lowerBound - shift))
            } else {
                break
            }
        }
        return .kept(clamp(time - shift))
    }

    public func time(of time: Double) -> Double {
        position(of: time).time
    }

    private func clamp(_ time: Double) -> Double {
        min(max(0, time), keptDuration)
    }

    /// The kept part of `start...end`, joined across the cuts inside it; nil when none of it is kept.
    public func span(from start: Double, to end: Double) -> Range<Double>? {
        let end = max(start, end)
        let from = position(of: start)
        let to = position(of: end)
        if end > start {
            guard keptOverlap(from: start, to: end) > 0 else { return nil }
        } else if case .cut = from {
            return nil
        }
        return from.time..<max(from.time, to.time)
    }

    private func keptOverlap(from start: Double, to end: Double) -> Double {
        var total = 0.0
        for range in kept {
            let upper = range.upperBound >= duration ? Double.infinity : range.upperBound
            let overlap = min(end, upper) - max(start, range.lowerBound)
            if overlap > 0 { total += overlap }
        }
        return total
    }
}
