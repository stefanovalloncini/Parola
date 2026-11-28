import Foundation

public struct ETACalculator: Sendable {
    private struct Sample: Sendable {
        let progress: Double
        let date: Date
    }
    private var first: Sample?
    private var recent: [Sample] = []
    private var latest: Sample?
    private var longestGap: TimeInterval = 0
    private let rateWindow: TimeInterval
    private let minimumSpan: TimeInterval
    private let postShare: Double
    private var smoothedFinish: Date?
    private static let smoothingFactor = 0.5
    private static let gapsToSpan = 1.5

    /// `rateWindow` is how many seconds of the latest run the rate comes from. `minimumSpan` is how long a run is watched, and at least
    /// 1.5 times its longest wait between updates, before it gives an estimate. `postShare` is the work after the last update, as a share of the run.
    public init(rateWindow: TimeInterval = 90, minimumSpan: TimeInterval = 0, postShare: Double = 0) {
        self.rateWindow = rateWindow
        self.minimumSpan = minimumSpan
        self.postShare = postShare
    }

    /// A chunked decode finishes its chunks in turns, so progress moves in bursts and stalls between them: a rate read inside the
    /// first burst is two to three times off. This waits out a turn, takes the rate over the whole run, and adds the checks that follow.
    public static var decoding: ETACalculator { ETACalculator(rateWindow: .infinity, minimumSpan: 25, postShare: 0.03) }

    public mutating func observe(progress: Double, at date: Date = Date()) {
        let clamped = min(1, max(0, progress))
        let sample = Sample(progress: clamped, date: date)
        if first == nil { first = sample }
        if let previous = latest { longestGap = max(longestGap, date.timeIntervalSince(previous.date)) }
        latest = sample
        recent.append(sample)
        while recent.count > 2, date.timeIntervalSince(recent[1].date) >= rateWindow { recent.removeFirst() }
        guard let remaining = remainingSeconds(at: date) else { return }
        let candidate = date.addingTimeInterval(remaining)
        if let current = smoothedFinish {
            let step = candidate.timeIntervalSince(current) * Self.smoothingFactor
            smoothedFinish = current.addingTimeInterval(step)
        } else {
            smoothedFinish = candidate
        }
    }

    public mutating func reset() {
        first = nil
        recent = []
        latest = nil
        longestGap = 0
        smoothedFinish = nil
    }

    public func remainingSeconds(at date: Date = Date()) -> TimeInterval? {
        guard let first, let latest else { return nil }
        if latest.progress >= 1 { return 0 }
        let base = recent.first.flatMap { $0.progress < latest.progress ? $0 : nil } ?? first
        guard latest.progress > base.progress else { return nil }
        let elapsed = latest.date.timeIntervalSince(base.date)
        guard elapsed > 0 else { return nil }
        let rate = (latest.progress - base.progress) / elapsed
        guard rate > 0 else { return nil }
        guard latest.date.timeIntervalSince(first.date) >= (minimumSpan > 0 ? max(minimumSpan, Self.gapsToSpan * longestGap) : 0) else { return nil }
        let decode = (1 - latest.progress) / rate
        let remaining = decode + postShare * (latest.date.timeIntervalSince(first.date) + decode)
        guard remaining.isFinite else { return nil }
        return max(0, remaining)
    }

    /// Smoothed wall-clock time the job is expected to finish, so a countdown glides between coarse progress updates instead of snapping.
    public func projectedFinish() -> Date? {
        if let latest, latest.progress >= 1 { return latest.date }
        return smoothedFinish
    }

    public static func format(_ seconds: TimeInterval) -> String {
        let total = Int(exactly: max(0, seconds).rounded()) ?? .max
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
