import Foundation
import os

/// How far a live session is behind its audio, written by the session and read by the app at its own tick.
public final class LiveBacklog: Sendable {
    private struct Reading {
        var heardSamples = 0
        var decodedSamples = 0
        var dropped = false
    }

    private let sampleRate: Double
    private let reading = OSAllocatedUnfairLock(initialState: Reading())

    public init(sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
    }

    func heard(_ samples: Int) {
        reading.withLock { $0.heardSamples += samples }
    }

    func decoded(through total: Int) {
        reading.withLock { $0.decodedSamples = max($0.decodedSamples, total) }
    }

    public func markDropped() {
        reading.withLock { $0.dropped = true }
    }

    /// Seconds of heard audio no decode has covered yet.
    public var undecodedSeconds: Double {
        let (heard, decoded) = reading.withLock { ($0.heardSamples, $0.decodedSamples) }
        return Double(max(0, heard - decoded)) / sampleRate
    }

    /// True once any heard audio was thrown away before it was decoded.
    public var droppedAudio: Bool {
        reading.withLock { $0.dropped }
    }
}
