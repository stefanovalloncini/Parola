import Foundation

/// The date things may be deleted for good by. A clock found far ahead of the last look counts only once it has stood for three days,
/// so a wrong date that is put right in between costs nothing. The look before it still counts.
public struct ClockTrust: Codable, Equatable, Sendable {
    /// A step longer than this between two looks may be a clock that jumped, and so long the new date has to stand.
    public static let patience: TimeInterval = 3 * 86_400
    public static let defaultsKey = "clockTrust"

    public private(set) var trusted = Date.distantPast
    private var seen: Date?
    private var doubtedSince: Date?

    public init() {}

    /// Notes that the clock reads `now` and returns the date to delete by, never later than `now`.
    public mutating func look(at now: Date) -> Date {
        defer { seen = now }
        guard let seen else {
            doubtedSince = now
            return trusted
        }
        guard now >= seen else {
            trusted = min(trusted, now)
            doubtedSince = now.timeIntervalSince(trusted) > Self.patience ? min(doubtedSince ?? now, now) : nil
            return trusted
        }
        if now.timeIntervalSince(seen) > Self.patience {
            // Found due at two looks days apart, an item may go, so somebody who opens Parola once a month isn't kept waiting for good.
            if let doubtedSince { trusted = doubtedSince }
            doubtedSince = now
        } else if let since = doubtedSince {
            guard now.timeIntervalSince(since) >= Self.patience else { return trusted }
            doubtedSince = nil
            trusted = now
        } else {
            trusted = now
        }
        return trusted
    }

    /// The same look, kept in `defaults` from one launch to the next.
    @MainActor
    public static func date(at now: Date = Date(), in defaults: UserDefaults) -> Date {
        var trust = defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(ClockTrust.self, from: $0) } ?? ClockTrust()
        let date = trust.look(at: now)
        if let data = try? JSONEncoder().encode(trust) { defaults.set(data, forKey: defaultsKey) }
        return date
    }
}
