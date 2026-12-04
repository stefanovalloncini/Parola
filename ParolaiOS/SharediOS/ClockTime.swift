import Foundation

enum ClockTime {
    static func string(_ seconds: Double) -> String {
        let total = Int(exactly: max(0, seconds).rounded(.towardZero)) ?? 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func remaining(duration: Double, elapsed: Double) -> String {
        "\u{2212}" + string(max(0, duration - elapsed))
    }
}
