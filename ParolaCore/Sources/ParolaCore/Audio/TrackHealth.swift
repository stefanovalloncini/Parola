import Foundation

/// How a running take's track is doing, as its meter tells it: sending, sending nothing at all, or sending only zeros.
public enum TrackHealth: Sendable, Equatable {
    case sending
    /// No buffer for longer than the limit, or none at all that long after the track came up.
    case sendsNothing
    /// Buffers arrive, but every sample in them has been zero for longer than the limit: an input cut off, not a quiet room.
    case allZeros

    /// Read off `meter` at `now`, counting from `since`, when the track came up or its watch last started, so a pause or a
    /// track that has only just come up is never held against it.
    public static func of(
        _ meter: LevelMeter, since start: ContinuousClock.Instant, limit: Duration, firstBufferLimit: Duration,
        now: ContinuousClock.Instant = .now
    ) -> TrackHealth {
        guard let last = meter.lastReadingAt else {
            return start.duration(to: now) > firstBufferLimit ? .sendsNothing : .sending
        }
        if max(last, start).duration(to: now) > limit { return .sendsNothing }
        if let zeros = meter.zerosSince, max(zeros, start).duration(to: now) > limit { return .allZeros }
        return .sending
    }
}
