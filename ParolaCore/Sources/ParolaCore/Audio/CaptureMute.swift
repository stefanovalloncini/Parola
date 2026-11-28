import Foundation
import os

/// Silences a stretch of captured audio, so a sound the app plays as a dictation take starts never reaches the engine. It works on 16 kHz mono samples, the rate both dictation captures hand over.
public final class CaptureMute: Sendable {
    public static let sampleRate = 16_000

    private struct Window {
        var start: ContinuousClock.Instant
        var end: ContinuousClock.Instant
    }

    private static let nanosecondsPerSample: Int64 = 1_000_000_000 / Int64(sampleRate)
    private let window = OSAllocatedUnfairLock<Window?>(initialState: nil)

    public init() {}

    /// The audio from `start` for `duration` becomes silence. A window that is still open grows to cover this one.
    public func mute(for duration: Duration, from start: ContinuousClock.Instant = .now) {
        let end = start + duration
        window.withLock { current in
            guard let open = current, open.end > start else {
                current = Window(start: start, end: end)
                return
            }
            current = Window(start: min(open.start, start), end: max(open.end, end))
        }
    }

    /// Zeroes the samples of a buffer, whose first one was captured at `first`, that fall inside the window, and returns how many.
    @discardableResult
    public func silence(_ samples: UnsafeMutableBufferPointer<Float>, startingAt first: ContinuousClock.Instant) -> Int {
        guard let range = muted(count: samples.count, startingAt: first) else { return 0 }
        for index in range { samples[index] = 0 }
        return range.count
    }

    /// For a buffer handed over the moment its last sample was captured.
    @discardableResult
    public func silence(_ samples: UnsafeMutableBufferPointer<Float>, endingAt last: ContinuousClock.Instant) -> Int {
        silence(samples, startingAt: last - .nanoseconds(Int64(samples.count) * Self.nanosecondsPerSample))
    }

    /// The samples as they are when no window touches them, so a take with no sound pays for a lock and nothing more.
    public func silenced(_ samples: [Float], startingAt first: ContinuousClock.Instant) -> [Float] {
        guard let range = muted(count: samples.count, startingAt: first) else { return samples }
        var copy = samples
        for index in range { copy[index] = 0 }
        return copy
    }

    /// For a buffer handed over the moment its last sample was captured.
    public func silenced(_ samples: [Float], endingAt last: ContinuousClock.Instant = .now) -> [Float] {
        silenced(samples, startingAt: last - .nanoseconds(Int64(samples.count) * Self.nanosecondsPerSample))
    }

    private func muted(count: Int, startingAt first: ContinuousClock.Instant) -> Range<Int>? {
        guard count > 0, let open = window.withLock({ $0 }) else { return nil }
        let from = Self.samples(before: first.duration(to: open.start))
        let to = min(count, Self.samples(before: first.duration(to: open.end)))
        return from < to ? from..<to : nil
    }

    /// How many samples start before the moment `offset` after the buffer's first one.
    private static func samples(before offset: Duration) -> Int {
        let parts = offset.components
        let nanoseconds = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
        guard nanoseconds > 0 else { return 0 }
        return Int((nanoseconds + nanosecondsPerSample - 1) / nanosecondsPerSample)
    }
}
