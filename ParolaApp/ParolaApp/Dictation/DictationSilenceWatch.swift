import Foundation

/// Whether a dictation has heard nothing since it started listening, long enough to say so.
struct DictationSilenceWatch: Equatable {
    static let window: Duration = .milliseconds(1500)
    static let tick: Duration = .milliseconds(250)
    /// The start sound can reach the microphone; sound this soon after the start doesn't count.
    static let startSoundAllowance: Duration = .milliseconds(300)

    let start: ContinuousClock.Instant
    private(set) var heard = false

    init(start: ContinuousClock.Instant) {
        self.start = start
    }

    mutating func warns(lastSound: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        if let lastSound, lastSound > start + Self.startSoundAllowance { heard = true }
        return !heard && now - start >= Self.window
    }
}
