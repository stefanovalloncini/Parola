import Foundation

/// How a running take's track is doing, as its meter tells it: sending, sending nothing at all, or sending only zeros.
public enum TrackHealth: Sendable, Equatable {
    case sending
    /// No buffer for longer than the limit, or none at all that long after the track came up.
    case sendsNothing
    /// Buffers arrive, but every sample since the track came up has been zero, for longer than the limit: an input cut off, not
    /// a quiet room. One that has sent sound once never reads so, as a gated microphone or a loopback device rests on zeros.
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
        if meter.lastSignalAt == nil, let first = meter.firstReadingAt, max(first, start).duration(to: now) > limit { return .allZeros }
        return .sending
    }
}
