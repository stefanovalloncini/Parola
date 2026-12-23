import Foundation
import os

/// Audio a run could not decode, so words spoken there are missing: how long it lasts in all, and in how many places.
public struct SkippedAudio: Codable, Hashable, Sendable {
    public var seconds: Double
    public var places: Int

    public init(seconds: Double, places: Int) {
        self.seconds = seconds
        self.places = places
    }

    /// Both together: what the file wouldn't give, and what the engine lost of the rest. nil when neither lost any.
    static func joined(_ one: SkippedAudio?, _ other: SkippedAudio?) -> SkippedAudio? {
        guard let one, let other else { return one ?? other }
        return SkippedAudio(seconds: one.seconds + other.seconds, places: one.places + other.places)
    }
}

/// What an engine gathers of the stretches whose decode failed while the rest of the run went on.
final class LostAudio: Sendable {
    private let lost = OSAllocatedUnfairLock<SkippedAudio?>(initialState: nil)

    var skipped: SkippedAudio? { lost.withLock { $0 } }

    func add(seconds: Double) {
        guard seconds > 0 else { return }
        lost.withLock { $0 = SkippedAudio.joined($0, SkippedAudio(seconds: seconds, places: 1)) }
    }
}
