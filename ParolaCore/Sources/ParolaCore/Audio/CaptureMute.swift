import Foundation
import os

/// Silences stretches of captured audio: a sound the app plays as a dictation take starts, so it never reaches the engine,
/// or a microphone muted during a take, so nothing said while it is reaches the file or the live text. It works on mono
/// samples, at 16 kHz unless told otherwise, and zeroes them in place, so a muted stretch keeps its length.
public final class CaptureMute: Sendable {
    public static let sampleRate = 16_000

    private struct Window {
        var start: ContinuousClock.Instant
        /// Nil while a held mute is still on.
        var end: ContinuousClock.Instant?
    }

    private struct State {
        var timed: Window?
        /// The held mutes, oldest first; kept after they end for the buffers still on their way.
        var held: [Window] = []
    }

    private static let nanosecondsPerSecond: Int64 = 1_000_000_000
    private static let keptHeld = 16
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// The audio from `start` for `duration` becomes silence. A window that is still open grows to cover this one.
    public func mute(for duration: Duration, from start: ContinuousClock.Instant = .now) {
        let end = start + duration
        state.withLock { state in
            guard let open = state.timed, let openEnd = open.end, openEnd > start else {
                state.timed = Window(start: start, end: end)
                return
            }
            state.timed = Window(start: min(open.start, start), end: max(openEnd, end))
        }
    }

    /// The audio from `start` on becomes silence until `release(at:)`; a mute already held stays as it was.
    public func hold(from start: ContinuousClock.Instant = .now) {
        state.withLock { state in
            guard state.held.last.map({ $0.end != nil }) ?? true else { return }
            state.held.append(Window(start: start, end: nil))
            if state.held.count > Self.keptHeld { state.held.removeFirst(state.held.count - Self.keptHeld) }
        }
    }

    /// Ends the held mute at `end`: audio captured from then on comes through.
    public func release(at end: ContinuousClock.Instant = .now) {
        state.withLock { state in
            guard let last = state.held.indices.last, state.held[last].end == nil else { return }
            state.held[last].end = max(end, state.held[last].start)
        }
    }

    /// When the latest held mute ended; nil while one is held or none ever was.
    public var heldEndedAt: ContinuousClock.Instant? {
        state.withLock { $0.held.last?.end }
    }

    /// A mute is held now.
    public var isHeld: Bool {
        state.withLock { $0.held.last.map { $0.end == nil } ?? false }
    }

    /// Zeroes the samples of a buffer, whose first one was captured at `first`, that fall inside a window, and returns how many.
    @discardableResult
    public func silence(
        _ samples: UnsafeMutableBufferPointer<Float>, startingAt first: ContinuousClock.Instant, sampleRate: Int = sampleRate
    ) -> Int {
        let ranges = muted(count: samples.count, startingAt: first, sampleRate: sampleRate)
        for range in ranges {
            for index in range { samples[index] = 0 }
        }
        return Self.count(of: ranges)
    }

    /// For a buffer handed over the moment its last sample was captured.
    @discardableResult
    public func silence(
        _ samples: UnsafeMutableBufferPointer<Float>, endingAt last: ContinuousClock.Instant, sampleRate: Int = sampleRate
    ) -> Int {
        silence(samples, startingAt: last - Self.length(of: samples.count, at: sampleRate), sampleRate: sampleRate)
    }

    /// The samples as they are when no window touches them, so a take with no sound pays for a lock and nothing more.
    public func silenced(_ samples: [Float], startingAt first: ContinuousClock.Instant) -> [Float] {
        let ranges = muted(count: samples.count, startingAt: first)
        guard !ranges.isEmpty else { return samples }
        var copy = samples
        for range in ranges {
            for index in range { copy[index] = 0 }
        }
        return copy
    }

    /// For a buffer handed over the moment its last sample was captured.
    public func silenced(_ samples: [Float], endingAt last: ContinuousClock.Instant = .now) -> [Float] {
        silenced(samples, startingAt: last - Self.length(of: samples.count, at: Self.sampleRate))
    }

    private static func length(of samples: Int, at sampleRate: Int) -> Duration {
        .nanoseconds(Int64(samples) * nanosecondsPerSecond / Int64(sampleRate))
    }

    private func muted(count: Int, startingAt first: ContinuousClock.Instant, sampleRate: Int = sampleRate) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let windows = state.withLock { state -> [Window] in
            guard state.timed != nil || !state.held.isEmpty else { return [] }
            return (state.timed.map { [$0] } ?? []) + state.held
        }
        return windows.compactMap { window in
            let from = Self.samples(before: first.duration(to: window.start), at: sampleRate)
            let to = window.end.map { min(count, Self.samples(before: first.duration(to: $0), at: sampleRate)) } ?? count
            return from < to ? from..<to : nil
        }
    }

    private static func count(of ranges: [Range<Int>]) -> Int {
        var zeroed = IndexSet()
        for range in ranges { zeroed.insert(integersIn: range) }
        return zeroed.count
    }

    /// How many samples start before the moment `offset` after the buffer's first one.
    private static func samples(before offset: Duration, at sampleRate: Int) -> Int {
        guard offset > .zero else { return 0 }
        let parts = offset.components
        let nanoseconds = parts.attoseconds / nanosecondsPerSecond
        return Int(parts.seconds) * sampleRate + Int((nanoseconds * Int64(sampleRate) + nanosecondsPerSecond - 1) / nanosecondsPerSecond)
    }
}
