import AVFoundation
import Foundation
import os

/// The host time a capture's file has reached. A tap sends no buffers while nothing plays or while it is built again, a
/// microphone none while it restarts or drops out, and that stretch goes into the file as silence, so the file keeps the
/// take's own time. Host time stands still while the Mac sleeps, as the recording does.
final class HostTimeline: Sendable {
    /// A tap's buffers closer together than this are jitter, not a gap.
    static let threshold: Duration = .milliseconds(100)
    /// The same for a microphone's, and how far one of its stamps may lie outside what its arrival allows.
    static let micThreshold: Duration = .milliseconds(50)
    /// The part of the time by which a microphone's clock may run fast or slow without it counting as a gap: the mixer paces
    /// up to `driftTolerance` over the whole take, and silence here would hide the drift from it.
    static let micDrift = 0.75 * MeetingTakeMixer.driftTolerance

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
        var pausedAt: UInt64?
        /// The pauses that ended, which a microphone's late buffers are placed around.
        var pauses: [Range<UInt64>] = []
        /// When the latest of them did, until a microphone's buffer reaches past it.
        var resumedAt: UInt64?
        /// Added to the microphone engine's stamps, once one of them couldn't be true.
        var correction: UInt64 = 0

        /// A moment as the file counts since the latest pause: moved up by what was paused after it.
        func pastPauses(_ hostTime: UInt64) -> UInt64 {
            var moment = hostTime
            for pause in pauses.reversed() {
                guard hostTime < pause.upperBound else { break }
                moment += pause.upperBound - max(pause.lowerBound, hostTime)
            }
            return moment
        }

        /// When a microphone's buffer was heard, or nil for one that can only follow the last. `earliest` is given after a pause and
        /// for a new engine. Virtual inputs stamp times that are off by half a minute: a stamp that can't be true gives way to the
        /// buffer's arrival, or to the file's end when it lies before that, and the engine's later ones are corrected by as much.
        mutating func heard(_ stamp: UInt64?, length: UInt64, arrival: UInt64, earliest: UInt64?) -> UInt64? {
            let byArrival = arrival - min(length, arrival), slack = UInt64(HostTimeline.micJitter)
            guard let stamp else { return earliest == nil ? nil : byArrival }
            let start = stamp &+ correction
            if start > byArrival + slack || start + slack < earliest ?? 0 {
                correction = byArrival &- stamp
                return byArrival
            }
            if earliest == nil, case .counting(let reached) = position, pastPauses(start) + slack < reached {
                correction = reached &- stamp
                return nil
            }
            return start
        }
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
            if paused {
                state.pausedAt = state.pausedAt ?? hostTime
            } else if let from = state.pausedAt {
                state.pauses.append(from..<max(from, hostTime))
                state.pausedAt = nil
                state.resumedAt = hostTime
            }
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

    /// Where a microphone's buffer goes in its file.
    struct Place {
        /// The silence owed before it.
        var gap: Duration?
        /// What of it was heard in a pause and stays out of the take, counted from its start, the last part first.
        var pausedParts: [Range<Duration>] = []
    }

    /// Places a microphone's buffer of `length` that reached the capture at `arrival` and can't have been heard before `earliest`;
    /// the file then ends with it. Nil when all of it was heard in a pause.
    func place(stamp: UInt64?, length: UInt64, arrival: UInt64, earliest: UInt64, isNewEngine: Bool) -> Place? {
        state.withLock { state in
            if case .paused = state.position { return nil }
            if isNewEngine { state.correction = 0 }
            let isUnsettled = isNewEngine || state.resumedAt != nil
            guard let start = state.heard(stamp, length: length, arrival: arrival, earliest: isUnsettled ? earliest : nil) else {
                if case .counting(let reached) = state.position { state.position = .counting(from: reached + length) }
                return Place()
            }
            let reachesResume = state.resumedAt.map { start + length > $0 } ?? false
            if reachesResume { state.resumedAt = nil }
            let from = state.pastPauses(start), to = state.pastPauses(start + length)
            guard to > from else { return nil }
            var place = Place()
            for pause in state.pauses.reversed() {
                guard pause.upperBound > start else { break }
                let part = pause.clamped(to: start..<(start + length))
                if !part.isEmpty { place.pausedParts.append(Self.duration(part.lowerBound - start)..<Self.duration(part.upperBound - start)) }
            }
            let reached = if case .counting(let reached) = state.position { reached } else { from }
            let owed = Int64(bitPattern: from &- reached)
            if owed >= (isNewEngine || reachesResume ? 1 : Self.micJitter) {
                place.gap = Self.duration(UInt64(owed))
                state.position = .counting(from: to)
            } else {
                let drift = Int64(Double(length) * Self.micDrift)
                state.position = .counting(from: (reached + (to - from)) &+ UInt64(bitPattern: min(max(owed, -drift), drift)))
            }
            return place
        }
    }

    private static let micJitter = Int64(ticks(UInt64(micThreshold / .nanoseconds(1))))

    private static func duration(_ ticks: UInt64) -> Duration {
        .nanoseconds(Int64(nanoseconds(ticks)))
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

/// The earliest moment a microphone's buffer can have been heard, told by how its tap hands buffers over: as late as they were
/// held up, and never before the engine was asked for.
struct ArrivalBound {
    private var last: UInt64
    private var heldUp: Int64 = 0

    init(openedAt: UInt64) {
        last = openedAt
    }

    mutating func earliestStart(arrival: UInt64, length: UInt64) -> UInt64 {
        let length = Int64(length), late = Int64(bitPattern: arrival &- last) - length
        last = arrival
        // Buffers that were held up come in one go afterwards; what is left once they come in step again was a gap.
        heldUp = max(0, heldUp + late - (abs(late) < length / 2 ? heldUp / 4 : 0))
        return arrival - min(arrival, UInt64(length + heldUp))
    }
}
