import Foundation

public enum Timecode {
    /// H:MM:SS for durations over an hour, MM:SS otherwise.
    public static func format(_ seconds: Double) -> String {
        let total = Int(exactly: max(0, seconds).rounded(.towardZero)) ?? .max
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    /// ``format(_:)`` with the milliseconds after a point when `milliseconds` is true: `01:05.432`, rounded to the
    /// nearest millisecond as the subtitle exports round.
    public static func format(_ seconds: Double, milliseconds: Bool) -> String {
        guard milliseconds else { return format(seconds) }
        let total = Int(exactly: (max(0, seconds) * 1000).rounded()) ?? .max
        return format(Double(total / 1000)) + String(format: ".%03d", total % 1000)
    }

    /// Parses MM:SS or HH:MM:SS into seconds. Returns nil for malformed input.
    public static func parse(_ string: String) -> Double? {
        let parts = string.split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total: Int = 0
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            // A huge field (reachable from the jump-to-time box and t= deep links) traps a plain total * 60.
            let (scaled, mulOverflow) = total.multipliedReportingOverflow(by: 60)
            guard !mulOverflow else { return nil }
            let (sum, addOverflow) = scaled.addingReportingOverflow(value)
            guard !addOverflow else { return nil }
            total = sum
        }
        return Double(total)
    }
}
