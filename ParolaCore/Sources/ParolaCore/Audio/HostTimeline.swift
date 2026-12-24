import AVFoundation
import Foundation
import os

/// The host time a tap's file has reached. A tap sends no buffers while nothing plays or while it is built again, and that
/// stretch goes into the file as silence, so the file keeps the take's own time. Host time stands still while the Mac sleeps,
/// as the recording does.
final class HostTimeline: Sendable {
    /// Buffers closer together than this are jitter, not a gap.
    static let threshold: Duration = .milliseconds(100)

    private enum Position {
        case notStarted
        case counting(from: UInt64)
        /// A pause is a cut in the take; what was missed before it is still owed.
        case paused(owed: UInt64)
    }

    private struct State {
        var position = Position.notStarted
        /// The file ends in silence rather than in a buffer, so what comes before the next buffer is a gap however short.
        var endsInQuiet = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let oneApp: Bool

    /// `oneApp` is a take of one app: gaps too short to fill add up, and buffers that come too late for their place are left out.
    init(oneApp: Bool = false) {
        self.oneApp = oneApp
    }

    func begin(at hostTime: UInt64) {
        state.withLock { $0 = State(position: .counting(from: hostTime)) }
    }

    func setPaused(_ paused: Bool, at hostTime: UInt64) {
        state.withLock { state in
            switch state.position {
            case .counting(let reached) where paused:
                state.position = .paused(owed: hostTime > reached ? hostTime - reached : 0)
            case .paused(let owed) where !paused:
                state.position = .counting(from: hostTime - min(owed, hostTime))
            case .notStarted, .counting, .paused:
                break
            }
        }
    }

    /// The silence owed before a buffer that runs from `start` to `end`; the file then reaches `end`.
    func gap(from start: UInt64, to end: UInt64) -> Duration? {
        state.withLock { state in
            guard case .counting(let reached) = state.position else { return nil }
            let silence = Self.silence(from: reached, to: start, counted: state.endsInQuiet)
            // A gap too short to fill stays owed, so many of them add up to one that is filled, and a buffer stamped early
            // takes from what is owed. After a quiet stretch such a buffer lost its early part instead.
            let staysOwed = oneApp && silence == nil && !(state.endsInQuiet && start < reached)
            state.position = .counting(from: staysOwed ? reached + (end - start) : max(reached, end))
            state.endsInQuiet = false
            return silence
        }
    }

    enum Lateness: Equatable {
        /// The first part of the buffer comes after its place went into the file as silence.
        case partly(Duration)
        case wholly
    }

    /// Whether a one-app take's buffer from `start` to `end` comes too late for its place. What does is left out: written
    /// now, it would push everything after it out of step.
    func lateness(from start: UInt64, to end: UInt64) -> Lateness? {
        state.withLock { state in
            guard oneApp, state.endsInQuiet, case .counting(let reached) = state.position, start < reached else { return nil }
            return end <= reached ? .wholly : .partly(.nanoseconds(Int64(Self.nanoseconds(reached - start))))
        }
    }

    /// The frames of silence owed up to `hostTime` while no buffer comes. The file reaches the end of the last whole one, and
    /// the rest of a frame stays owed, so a long quiet stretch written bit by bit keeps its length.
    func quiet(upTo hostTime: UInt64, sampleRate: Double) -> AVAudioFrameCount? {
        state.withLock { state in
            guard case .counting(let reached) = state.position,
                  let silence = Self.silence(from: reached, to: hostTime, counted: false) else { return nil }
            let frames = AVAudioFrameCount(silence.wallSeconds * sampleRate)
            let written = Self.ticks(UInt64((Double(frames) * 1e9 / sampleRate).rounded()))
            state.position = .counting(from: reached + written)
            state.endsInQuiet = true
            return frames
        }
    }

    /// The silence owed when the take ends at `hostTime`; counting stops.
    func close(at hostTime: UInt64) -> Duration? {
        state.withLock { state in
            defer { state.position = .notStarted }
            switch state.position {
            case .notStarted: return nil
            case .counting(let reached): return Self.silence(from: reached, to: hostTime, counted: state.endsInQuiet)
            case .paused(let owed): return Self.silence(from: 0, to: owed, counted: state.endsInQuiet)
            }
        }
    }

    private static func silence(from: UInt64, to: UInt64, counted: Bool) -> Duration? {
        guard to > from else { return nil }
        let gap = Duration.nanoseconds(Int64(Self.nanoseconds(to - from)))
        return counted || gap >= threshold ? gap : nil
    }

    static func hostTime(of stamp: UnsafePointer<AudioTimeStamp>) -> UInt64? {
        let time = stamp.pointee
        return time.mFlags.contains(.hostTimeValid) && time.mHostTime != 0 ? time.mHostTime : nil
    }

    private static let timebase: mach_timebase_info = {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        return info
    }()

    static func nanoseconds(_ ticks: UInt64) -> UInt64 {
        scaled(ticks, by: timebase.numer, over: timebase.denom)
    }

    static func ticks(_ nanoseconds: UInt64) -> UInt64 {
        scaled(nanoseconds, by: timebase.denom, over: timebase.numer)
    }

    private static func scaled(_ value: UInt64, by factor: UInt32, over divisor: UInt32) -> UInt64 {
        UInt64(divisor).dividingFullWidth(value.multipliedFullWidth(by: UInt64(factor))).quotient
    }
}
