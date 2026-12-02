import Foundation

/// Audio a run could not decode and read as silence instead: how long it lasts in all, and in how many places.
public struct SkippedAudio: Codable, Hashable, Sendable {
    public var seconds: Double
    public var places: Int

    public init(seconds: Double, places: Int) {
        self.seconds = seconds
        self.places = places
    }
}
