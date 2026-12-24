import Foundation

/// Finds the recording nobody stopped: due once nothing has been heard for half an hour, and again only after a sound has started the count anew.
struct QuietTakeReminder {
    static let after: Duration = .seconds(30 * 60)

    private var takeID: Int?
    private var toldAt: ContinuousClock.Instant?

    /// `start` is when the take began to be listened to, or went on after a pause.
    mutating func isDue(
        take: Int, lastSound: ContinuousClock.Instant?, since start: ContinuousClock.Instant, now: ContinuousClock.Instant = .now
    ) -> Bool {
        if takeID != take { toldAt = nil }
        takeID = take
        if let toldAt {
            guard let lastSound, lastSound > toldAt else { return false }
            self.toldAt = nil
        }
        guard max(lastSound ?? start, start).duration(to: now) >= Self.after else { return false }
        toldAt = now
        return true
    }
}
