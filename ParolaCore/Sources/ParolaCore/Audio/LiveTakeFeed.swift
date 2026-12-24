import Accelerate
import Foundation
import os

/// One take's two audio sides, mixed into the single mono stream a live session listens to. The Mac side's first chunk is
/// sample 0, as in the take's file; the feed also keeps what the speaker labels need: each side's level per 50 ms window
/// and the recent mix.
public final class LiveTakeFeed: Sendable {
    static let sampleRate = 16_000
    static let chunkSamples = sampleRate / 10
    static let windowSamples = sampleRate / 20
    static let maxSideWait = sampleRate / 4
    /// A side that keeps losing sound for coming too late, this long, is behind for good and gets its place back.
    static let lateLimit: Duration = .seconds(1)
    /// How long a side that got its place back is held to the clock, as the rest of its backlog may still be coming.
    static let settleLimit: Duration = .seconds(30)
    static let heldLimitSamples = 60 * sampleRate
    static let maxLevelWindows = 10 * 60 * 20
    static let mixTailSamples = 90 * sampleRate

    private enum Side { case mac, mic }

    private struct Levels {
        var windows: [Double] = []
        var firstWindow = 0
        var partialSum = 0.0
        var partialCount = 0

        mutating func pad(_ count: Int) {
            var remaining = count
            while remaining > 0 {
                let take = min(LiveTakeFeed.windowSamples - partialCount, remaining)
                partialCount += take
                remaining -= take
                closeWindowIfFull()
            }
        }

        mutating func add(_ samples: ArraySlice<Float>) {
            var index = 0
            while index < samples.count {
                let take = min(LiveTakeFeed.windowSamples - partialCount, samples.count - index)
                var squares: Float = 0
                samples.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + index, 1, &squares, vDSP_Length(take)) }
                partialSum += Double(squares)
                partialCount += take
                index += take
                closeWindowIfFull()
            }
        }

        private mutating func closeWindowIfFull() {
            guard partialCount == LiveTakeFeed.windowSamples else { return }
            windows.append(partialSum / Double(LiveTakeFeed.windowSamples))
            partialSum = 0
            partialCount = 0
            let excess = windows.count - LiveTakeFeed.maxLevelWindows
            if excess > 1_200 {
                windows.removeFirst(excess)
                firstWindow += excess
            }
        }

        func series(from first: Int, to last: Int) -> ArraySlice<Double> {
            let upper = min(last, firstWindow + windows.count)
            let lower = max(first, firstWindow)
            guard upper > lower else { return [] }
            return windows[(lower - firstWindow)..<(upper - firstWindow)]
        }
    }

    /// `pending` holds the samples from the mixer's cursor up to `end`; a side that starts late has zeros in front of `begin`.
    private struct SideState {
        var begin: Int?
        var end = 0
        var pending: [Float] = []
        var levels = Levels()
        private var lateSince: ContinuousClock.Instant?
        private var lastLate: ContinuousClock.Instant?
        private var caughtUp: (at: ContinuousClock.Instant, end: Int)?

        mutating func store(_ chunk: [Float], cursor: Int, startingAt offset: Int, now: ContinuousClock.Instant) {
            var samples = chunk[...]
            if begin == nil {
                begin = offset
                end = offset
                pending = [Float](repeating: 0, count: max(0, offset - cursor))
                levels.pad(offset)
            }
            if let lastLate, lastLate.duration(to: now) > LiveTakeFeed.lateLimit { lateSince = nil }
            // Silence is no loss, and an app that is quiet gets its time as silence seconds late.
            if end < cursor, chunk.contains(where: { $0 != 0 }) {
                lastLate = now
                if let lateSince, lateSince.duration(to: now) > LiveTakeFeed.lateLimit { catchUp(to: cursor, at: now) }
                lateSince = lateSince ?? now
            }
            if end < cursor {
                let late = min(samples.count, cursor - end)
                levels.add(samples.prefix(late))
                end += late
                samples = samples.dropFirst(late)
            }
            samples = samples.prefix(room(at: now))
            guard !samples.isEmpty else { return }
            levels.add(samples)
            pending.append(contentsOf: samples)
            end += samples.count
        }

        /// Two clocks drift apart over a long meeting, and a capture can lose a moment: what this side hears from now on
        /// goes where the mix is, with some room to fall behind again.
        private mutating func catchUp(to cursor: Int, at now: ContinuousClock.Instant) {
            let room = LiveTakeFeed.maxSideWait / 2
            levels.pad(cursor + room - end)
            pending = [Float](repeating: 0, count: room)
            end = cursor + room
            lateSince = nil
            caughtUp = (now, end)
        }

        /// How much more this side may bring now. After a catch-up its backlog must not run ahead of the clock: the mix
        /// would follow, and the other side would be the late one from then on.
        private mutating func room(at now: ContinuousClock.Instant) -> Int {
            guard let caughtUp else { return .max }
            let since = caughtUp.at.duration(to: now)
            guard since <= LiveTakeFeed.settleLimit else {
                self.caughtUp = nil
                return .max
            }
            return max(0, caughtUp.end + Int(since / .seconds(1) * Double(LiveTakeFeed.sampleRate)) + LiveTakeFeed.maxSideWait - end)
        }

        func addPending(into mixed: inout [Float], cursor: Int) -> Range<Int>? {
            guard let begin else { return nil }
            let lower = max(0, begin - cursor)
            let upper = min(mixed.count, end - cursor)
            guard upper > lower else { return nil }
            pending.withUnsafeBufferPointer { source in
                mixed.withUnsafeMutableBufferPointer { out in
                    vDSP_vadd(out.baseAddress! + lower, 1, source.baseAddress! + lower, 1, out.baseAddress! + lower, 1, vDSP_Length(upper - lower))
                }
            }
            return lower..<upper
        }
    }

    private struct Mixer {
        var mac = SideState()
        var mic = SideState()
        var cursor = 0
        var firstArrival: ContinuousClock.Instant?
        var tail: [Float] = []
        var tailStart = 0
        var finished = false
    }

    private struct Delivery {
        var consumer: (@Sendable ([Float]) -> Void)?
        var held: [[Float]] = []
        var heldSamples = 0
        var droppedHeld = false
        var closed = false
    }

    private let mixer = OSAllocatedUnfairLock(initialState: Mixer())
    private let delivery = OSAllocatedUnfairLock(initialState: Delivery())
    private let rechunker: SampleRechunker
    private let now: @Sendable () -> ContinuousClock.Instant

    public convenience init() {
        self.init(now: { .now })
    }

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now
        let delivery = delivery
        rechunker = SampleRechunker(size: Self.chunkSamples) { chunk in
            delivery.withLock { state in
                guard !state.closed else { return }
                if let consumer = state.consumer {
                    consumer(chunk)
                    return
                }
                state.held.append(chunk)
                state.heldSamples += chunk.count
                while state.heldSamples > Self.heldLimitSamples, !state.held.isEmpty {
                    state.heldSamples -= state.held.removeFirst().count
                    state.droppedHeld = true
                }
            }
        }
    }

    /// The Mac side's tee.
    public var mac: @Sendable ([Float]) -> Void { { [self] in receive($0, from: .mac) } }

    /// Your microphone's tee, for a meeting that records it.
    public var mic: @Sendable ([Float]) -> Void { { [self] in receive($0, from: .mic) } }

    /// True when audio that arrived before a session attached overflowed what the feed keeps.
    public var droppedAudio: Bool {
        delivery.withLock { $0.droppedHeld }
    }

    /// Hands `consumer` everything held so far, then each new 100 ms chunk.
    public func attach(_ consumer: @escaping @Sendable ([Float]) -> Void) {
        delivery.withLock { state in
            guard !state.closed else { return }
            for chunk in state.held { consumer(chunk) }
            state.held = []
            state.heldSamples = 0
            state.consumer = consumer
        }
    }

    /// Delivers what the mix still holds, then closes the feed: later chunks are ignored.
    public func detach() {
        mixer.withLock { mixer in
            guard !mixer.finished else { return }
            mixer.finished = true
            let ends = [mixer.mac.begin.map { _ in mixer.mac.end }, mixer.mic.begin.map { _ in mixer.mic.end }].compactMap { $0 }
            if let end = ends.max() { hand(through: end, in: &mixer) }
            rechunker.flush()
        }
        delivery.withLock { state in
            state.consumer = nil
            state.closed = true
        }
    }

    /// Whether your mic dominates the span under the side rule, with the echo estimated over the half minute up to its end;
    /// false where the feed holds no levels.
    func micDominates(from start: TimeInterval, to end: TimeInterval) -> Bool {
        let window = Double(Self.windowSamples) / Double(Self.sampleRate)
        let first = max(0, Int(start / window))
        let last = Int((end / window).rounded(.up))
        guard last > first else { return false }
        let (lower, levels) = mixer.withLock { mixer in
            let lower = max(last - SideLevels.echoContext, mixer.mac.levels.firstWindow, mixer.mic.levels.firstWindow, 0)
            let levels = SideLevels(
                mac: Array(mixer.mac.levels.series(from: lower, to: last)), mic: Array(mixer.mic.levels.series(from: lower, to: last))
            )
            return (lower, levels)
        }
        guard last > max(first, lower) else { return false }
        return levels.micDominates((max(first, lower) - lower)..<(last - lower), echoFrom: 0..<(last - lower))
    }

    /// The mono mix for the span, clipped to the last 90 s the feed keeps; nil when none of it is left.
    func monoAudio(from start: TimeInterval, to end: TimeInterval) -> (samples: [Float], start: TimeInterval)? {
        mixer.withLock { mixer in
            let lower = max(mixer.tailStart, Int(start * Double(Self.sampleRate)))
            let upper = min(mixer.tailStart + mixer.tail.count, Int(end * Double(Self.sampleRate)))
            guard upper > lower else { return nil }
            return (Array(mixer.tail[(lower - mixer.tailStart)..<(upper - mixer.tailStart)]), Double(lower) / Double(Self.sampleRate))
        }
    }

    private func receive(_ chunk: [Float], from side: Side) {
        guard !chunk.isEmpty else { return }
        mixer.withLock { mixer in
            guard !mixer.finished else { return }
            let now = now()
            let first = mixer.firstArrival ?? now
            mixer.firstArrival = first
            let cursor = mixer.cursor
            let elapsed = first.duration(to: now)
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let otherStarted = (side == .mac ? mixer.mic.begin : mixer.mac.begin) != nil
            let offset = otherStarted ? max(cursor, Int(seconds * Double(Self.sampleRate))) : 0
            switch side {
            case .mac: mixer.mac.store(chunk, cursor: cursor, startingAt: offset, now: now)
            case .mic: mixer.mic.store(chunk, cursor: cursor, startingAt: offset, now: now)
            }
            let ends = [mixer.mac.begin.map { _ in mixer.mac.end }, mixer.mic.begin.map { _ in mixer.mic.end }].compactMap { $0 }
            guard let low = ends.min(), let high = ends.max() else { return }
            hand(through: ends.count == 2 ? max(low, high - Self.maxSideWait) : high, in: &mixer)
        }
    }

    private func hand(through target: Int, in mixer: inout Mixer) {
        let count = target - mixer.cursor
        guard count > 0 else { return }
        var mixed = [Float](repeating: 0, count: count)
        let covered = [mixer.mac.addPending(into: &mixed, cursor: mixer.cursor), mixer.mic.addPending(into: &mixed, cursor: mixer.cursor)].compactMap { $0 }
        if covered.count == 2 {
            let lower = max(covered[0].lowerBound, covered[1].lowerBound)
            let upper = min(covered[0].upperBound, covered[1].upperBound)
            if upper > lower {
                var half: Float = 0.5
                mixed.withUnsafeMutableBufferPointer { vDSP_vsmul($0.baseAddress! + lower, 1, &half, $0.baseAddress! + lower, 1, vDSP_Length(upper - lower)) }
            }
        }
        mixer.mac.pending.removeFirst(min(mixer.mac.pending.count, count))
        mixer.mic.pending.removeFirst(min(mixer.mic.pending.count, count))
        mixer.cursor = target
        mixer.tail.append(contentsOf: mixed)
        let excess = mixer.tail.count - Self.mixTailSamples
        if excess > Self.sampleRate {
            mixer.tail.removeFirst(excess)
            mixer.tailStart += excess
        }
        rechunker.append(mixed)
    }
}

/// Hands fixed-size chunks downstream, whatever size a capture delivers.
final class SampleRechunker: Sendable {
    private let size: Int
    private let downstream: @Sendable ([Float]) -> Void
    private let pending = OSAllocatedUnfairLock<[Float]>(initialState: [])

    init(size: Int, downstream: @escaping @Sendable ([Float]) -> Void) {
        self.size = size
        self.downstream = downstream
    }

    // Delivery stays under the lock so a flush can't overtake a chunk another thread has taken out; `downstream` never re-enters this class.
    func append(_ samples: [Float]) {
        pending.withLock { pending in
            pending.append(contentsOf: samples)
            while pending.count >= size {
                downstream(Array(pending.prefix(size)))
                pending.removeFirst(size)
            }
        }
    }

    func flush() {
        pending.withLock { pending in
            if !pending.isEmpty { downstream(pending) }
            pending = []
        }
    }
}
