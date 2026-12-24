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
    /// The longest a microphone may usually take to hand a buffer over. One that always takes longer has wrong stamps instead.
    static let micUsualDelay: Duration = .milliseconds(250)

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

        /// When a microphone's buffer was heard, or nil for one that can only follow the last. After a pause and for a new engine
        /// it is `isUnsettled`: nothing in the file bounds it, only how the tap hands buffers over. Virtual inputs stamp times
        /// that are off by half a minute: a stamp that can't be true gives way to the buffer's arrival, or to the file's end when
        /// it lies before that, and the engine's later ones are corrected by as much.
        mutating func heard(_ buffer: MicHandover, isUnsettled: Bool) -> UInt64? {
            let byArrival = buffer.arrival - min(buffer.length, buffer.arrival), slack = UInt64(HostTimeline.micJitter)
            guard let stamp = buffer.stamp else { return isUnsettled ? byArrival : nil }
            let start = stamp &+ correction
            let usual = min(max(buffer.smallestDelay &- Int64(bitPattern: correction), 0), HostTimeline.usualDelay)
            if start > byArrival + slack || isUnsettled && start + slack + buffer.heldUp + UInt64(usual) < byArrival {
                correction = byArrival &- stamp
                return byArrival
            }
            guard !isUnsettled, case .counting(let reached) = position else { return start }
            // The buffer before it reached past the latest resume, so all of this one was heard after it.
            let following = max(start, pauses.last?.upperBound ?? 0)
            if following + slack < reached {
                correction = reached &- stamp
                return nil
            }
            return following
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
        /// When its first sample was heard; nil when only its arrival tells.
        var heardAt: UInt64?
        /// All of it was heard in a pause.
        var isLeftOut = false
    }

    /// Places a microphone's buffer; unless it is left out, the file then ends with it.
    func place(_ buffer: MicHandover, isNewEngine: Bool) -> Place {
        state.withLock { state in
            if isNewEngine { state.correction = 0 }
            let length = buffer.length
            guard let start = state.heard(buffer, isUnsettled: isNewEngine || state.resumedAt != nil) else {
                if case .counting(let reached) = state.position { state.position = .counting(from: reached + length) }
                return Place(heardAt: buffer.stamp.map { $0 &+ state.correction })
            }
            var place = Place(heardAt: start)
            let reachesResume = state.resumedAt.map { start + length > $0 } ?? false
            if reachesResume { state.resumedAt = nil }
            let from = state.pastPauses(start), to = state.pastPauses(start + length)
            guard to > from else {
                // The take's track is placed by the first buffer that comes, so the file counts from there too.
                if case .notStarted = state.position { state.position = .counting(from: from) }
                place.isLeftOut = true
                return place
            }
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
    private static let usualDelay = Int64(ticks(UInt64(micUsualDelay / .nanoseconds(1))))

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

    static func milliseconds(_ ticks: Int64) -> Int {
        Int((Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e6).rounded())
    }

    static func ticks(_ nanoseconds: UInt64) -> UInt64 {
        scaled(nanoseconds, by: timebase.denom, over: timebase.numer)
    }

    private static func scaled(_ value: UInt64, by factor: UInt32, over divisor: UInt32) -> UInt64 {
        UInt64(divisor).dividingFullWidth(value.multipliedFullWidth(by: UInt64(factor))).quotient
    }
}

/// A microphone's buffer as its tap handed it over, in host time.
struct MicHandover {
    /// When its first sample was heard, as the input says it; nil when it says nothing, or what it said of the buffer before.
    let stamp: UInt64?
    let length: UInt64
    let arrival: UInt64
    /// How long it can have been held up, told by how the buffers before it came in.
    let heldUp: UInt64
    /// The least that a buffer of this engine before it took from its stamped end to its arrival, below zero for stamps ahead of
    /// it, and how many there were.
    let smallestDelay: Int64
    let earlier: Int
}

/// Watches how an engine's tap hands its buffers over, on the tap's thread, in a pause too.
struct MicHandoverWatch {
    private var lastArrival: UInt64
    private var lastStamp: UInt64 = 0
    private var heldUp: Int64 = 0
    private var smallestDelay: Int64?
    private var count = 0

    /// No buffer was heard before `openedAt`, when the engine was asked for.
    init(openedAt: UInt64) {
        lastArrival = openedAt
    }

    mutating func next(stamp: UInt64?, length: UInt64, arrival: UInt64) -> MicHandover {
        let late = Int64(bitPattern: arrival &- lastArrival) - Int64(length)
        lastArrival = arrival
        // Buffers that were held up come faster than they are long afterwards; what is left once they come in step was a gap.
        heldUp = max(0, heldUp + late - (abs(late) < Int64(length / 4) ? heldUp / 2 : 0))
        let stands = stamp.map { $0 >= lastStamp && $0 - lastStamp < length / 2 } ?? false
        let handover = MicHandover(
            stamp: stands ? nil : stamp, length: length, arrival: arrival, heldUp: UInt64(heldUp), smallestDelay: smallestDelay ?? 0, earlier: count
        )
        if let stamp {
            smallestDelay = min(smallestDelay ?? .max, Int64(bitPattern: arrival &- length &- stamp))
            lastStamp = stamp
        }
        count += 1
        return handover
    }
}
