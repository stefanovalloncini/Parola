import Accelerate
import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

/// A microphone take laid out in seconds of host time. The input hears short words at set moments and hands them over in tenths
/// of a second, on a grid of its own that no pause or drop-out falls on.
private final class ScriptedTake {
    enum Step {
        case hears(Double)
        /// The input sends nothing for a while and goes on in the same engine.
        case dropsOut(Double)
        case pause, resume
        /// Another engine, on an input at this rate, sends its first buffer `after` seconds later, its stamps `off` by so much.
        case restarts(rate: Double, channels: UInt32 = 1, after: Double, off: Double = 0)
        /// The same, with the engine still coming up until `comesUp`.
        case goesAway
        case comesUp(after: Double)
        /// The input hands its latest buffer over a second time.
        case repeats
        /// What the engine's stamps say from now on.
        case stamps(Stamps)
        /// The Mac is too busy to hand anything over, until it catches up in one go.
        case heldUp, catchesUp
        case sleeps(Double)
        case mutes, unmutes
    }

    enum Stamps {
        case off(Double)
        /// Each says what the last one did.
        case standing
        case zero, none
    }

    static let wordLength = 0.06
    private static let grid = 0.1

    private let hardware = FakeMicHardware(formats: [.builtInMic])
    private let record = SinkRecord()
    private let mute = CaptureMute()
    private let mic: MicAudioSource
    private let words: [Double]
    private let start: UInt64
    private var stamps = Stamps.off(0)
    private var lastStamp: UInt64 = 0
    private var firstHeard: Double?
    private var now = 0.0
    private var next = 0.0
    private var paused = false
    private typealias Heard = (at: Double, buffer: AVAudioPCMBuffer, stamp: UInt64?)
    private var held: [Heard]?
    private var latest: Heard?
    private var restart: (engine: DispatchSemaphore, task: Task<Void, any Error>)?

    init(words: [Double]) {
        self.words = words
        hardware.useManualTime()
        // Behind the real clock, so no moment of the take lies ahead of it.
        hardware.advance(.seconds(-60))
        start = hardware.hostTime(before: .zero)
        mic = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: nil, sink: record.sink, captureMute: mute, hardware: hardware.hardware, watch: nil
        )
    }

    /// The file, and how far from its start the app would place the track.
    func run(_ steps: [Step]) async throws -> (file: [Float], misplaced: Double) {
        try await mic.start()
        for step in steps { try await take(step) }
        let placed = mic.levelMeter.firstReadingAt.map { MicAudioSource.instant(ofHostTime: start).duration(to: $0) / .seconds(1) }
        await mic.cancel()
        return (record.samples.value, (placed ?? .infinity) - (firstHeard ?? 0))
    }

    private func take(_ step: Step) async throws {
        switch step {
        case .hears(let seconds):
            let end = now + seconds
            while next + Self.grid <= end + 1e-9 {
                advance(to: next + Self.grid)
                await handOver(from: next, lasting: Self.grid)
                next += Self.grid
            }
            advance(to: end)
        case .dropsOut(let seconds):
            if now - next > 1e-9 { await handOver(from: next, lasting: now - next) }
            advance(to: now + seconds)
            next = now
        case .pause:
            paused = true
            await mic.setPaused(true)
        case .resume:
            paused = false
            await mic.setPaused(false)
        case .restarts(let rate, let channels, let after, let off):
            hardware.setFormats([channels > 2 ? .discrete(channels, rate: rate) : AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!])
            try await mic.restartCapture()
            stamps = .off(off)
            next = now + after
        case .goesAway:
            restart = await mic.beginsRestart(on: hardware)
            next = .infinity
        case .comesUp(let after):
            restart?.engine.signal()
            try await restart?.task.value
            next = now + after
        case .repeats:
            if let latest { await deliver(latest) }
        case .stamps(let stamps):
            self.stamps = stamps
        case .heldUp:
            held = []
        case .catchesUp:
            let late = held ?? []
            held = nil
            for one in late { await deliver(one) }
        case .sleeps(let seconds):
            hardware.sleep(.seconds(seconds))
        case .mutes:
            mute.hold(from: MicAudioSource.instant(ofHostTime: hostTime(now)))
        case .unmutes:
            mute.release(at: MicAudioSource.instant(ofHostTime: hostTime(now)))
        }
    }

    private func advance(to moment: Double) {
        hardware.advance(.seconds(moment - now))
        now = moment
    }

    private func hostTime(_ seconds: Double) -> UInt64 {
        start + AVAudioTime.hostTime(forSeconds: seconds)
    }

    private func handOver(from begin: Double, lasting seconds: Double) async {
        guard let format = hardware.latest?.hardwareFormat else { return }
        let frames = AVAudioFrameCount((seconds * format.sampleRate).rounded())
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        for frame in 0..<Int(frames) {
            let moment = begin + Double(frame) / format.sampleRate
            let word = words.first { moment >= $0 && moment < $0 + Self.wordLength }
            for channel in 0..<Int(format.channelCount) { buffer.floatChannelData![channel][frame] = 0 }
            buffer.floatChannelData![Int(format.channelCount) - 1][frame] = word.map { Float(sin((moment - $0) * 2 * .pi * 1_000)) * 0.5 } ?? 0
        }
        let stamp: UInt64? = switch stamps {
        case .off(let seconds) where seconds < 0: hostTime(begin) - min(hostTime(begin), AVAudioTime.hostTime(forSeconds: -seconds))
        case .off(let seconds): hostTime(begin + seconds)
        case .standing: lastStamp
        case .zero: 0
        case .none: nil
        }
        lastStamp = stamp ?? 0
        let one = (begin, buffer, stamp)
        latest = one
        if held != nil { held?.append(one) } else { await deliver(one) }
    }

    private func deliver(_ one: Heard) async {
        let before = ContinuousClock.now
        guard hardware.latest?.deliver(one.buffer, hostTime: one.stamp ?? 0, untimed: one.stamp == nil) == true, !paused else { return }
        firstHeard = firstHeard ?? one.at
        await mic.hasTaken(since: before)
    }

    /// Where each word starts in the file, in seconds.
    static func words(in samples: [Float]) -> [Double] {
        var found: [Double] = [], quiet = 1_000
        for (index, sample) in samples.enumerated() {
            guard abs(sample) > 0.1 else {
                quiet += 1
                continue
            }
            if quiet > 400 { found.append(Double(index) / 16_000) }
            quiet = 0
        }
        return found
    }
}

private extension MicAudioSource {
    /// Waits until the one buffer delivered at `moment` has been written.
    func hasTaken(since moment: ContinuousClock.Instant) async {
        while (levelMeter.lastReadingAt ?? moment - .seconds(1)) < moment { await Task.yield() }
    }

    /// Starts a restart whose engine comes up only once it is signalled, and returns when it is on its way.
    func beginsRestart(on hardware: FakeMicHardware) async -> (engine: DispatchSemaphore, task: Task<Void, any Error>) {
        let engine = DispatchSemaphore(value: 0), engines = hardware.engines.count
        hardware.hangNextStarts(1, on: engine)
        let task = Task { try await self.restartCapture() }
        while hardware.engines.count == engines { await Task.yield() }
        return (engine, task)
    }
}

struct MicTimelineCase: Sendable, CustomTestStringConvertible {
    fileprivate let name: String
    fileprivate let steps: [ScriptedTake.Step]
    /// When each word is said, and where it belongs in the file; nil for one that has no place in it.
    let words: [(said: Double, lands: Double?)]
    let length: Double
    var misplaced = 0.0

    var testDescription: String { name }

    static let all = [
        MicTimelineCase(
            name: "the file starts with the first buffer", steps: [.dropsOut(1.5), .hears(1)],
            words: [(2, 0.5)], length: 1
        ),
        MicTimelineCase(
            name: "a pause that cuts two buffers",
            steps: [.hears(1.04), .pause, .hears(10), .resume, .hears(2)],
            words: [(0.5, 0.5), (5, nil), (11.06, 1.06), (12.5, 2.5)], length: 3
        ),
        MicTimelineCase(
            name: "buffers from before a pause and from in it that come after it",
            steps: [.hears(1), .heldUp, .hears(0.5), .pause, .hears(2), .resume, .hears(0.6), .catchesUp, .hears(0.9)],
            words: [(1.2, 1.2), (2.5, nil), (3.8, 1.8), (4.5, 2.5)], length: 3
        ),
        MicTimelineCase(
            name: "buffers from before two pauses that come after both",
            steps: [
                .hears(1), .heldUp, .hears(0.3), .pause, .hears(1), .resume, .hears(0.5), .pause, .hears(1), .resume, .hears(0.2),
                .catchesUp, .hears(1),
            ],
            words: [(1.1, 1.1), (1.8, nil), (2.5, 1.5), (3.2, nil), (4.5, 2.5)], length: 3
        ),
        MicTimelineCase(
            name: "buffers that come in a pause are left out and keep their time",
            steps: [.hears(1), .heldUp, .hears(0.5), .pause, .hears(1), .catchesUp, .hears(1), .resume, .hears(1)],
            words: [(1.2, nil), (2.5, nil), (4, 2)], length: 2.5
        ),
        MicTimelineCase(
            name: "a take that starts paused, with buffers from the pause after it and then a gap",
            steps: [.pause, .heldUp, .hears(0.5), .resume, .catchesUp, .dropsOut(1), .hears(1)],
            words: [(0.2, nil), (2, 1.5)], length: 2
        ),
        MicTimelineCase(
            name: "a mute keeps its length", steps: [.hears(1), .mutes, .hears(1), .unmutes, .hears(1)],
            words: [(0.5, 0.5), (1.5, nil), (2.5, 2.5)], length: 3
        ),
        MicTimelineCase(
            name: "another microphone at another rate",
            steps: [.hears(1), .restarts(rate: 24_000, after: 1.3), .hears(3)],
            words: [(0.5, 0.5), (2.5, 2.5), (3.5, 3.5)], length: 4
        ),
        MicTimelineCase(
            name: "another microphone whose first buffers come late",
            steps: [.hears(1), .restarts(rate: 44_100, after: 0.5), .heldUp, .hears(3), .catchesUp, .hears(1)],
            words: [(0.5, 0.5), (1.7, 1.7), (4.4, 4.4)], length: 5
        ),
        MicTimelineCase(
            name: "an engine restarted in a pause",
            steps: [.hears(1.04), .pause, .hears(1), .restarts(rate: 48_000, after: 0.33), .hears(1), .resume, .hears(1)],
            words: [(0.5, 0.5), (3.06, 1.06), (3.5, 1.5)], length: 1.97
        ),
        MicTimelineCase(
            name: "a stall that ends in a restart", steps: [.hears(1), .dropsOut(45), .restarts(rate: 48_000, after: 0.2), .hears(1.2)],
            words: [(0.5, 0.5), (46.5, 46.5)], length: 47.2
        ),
        MicTimelineCase(
            name: "a drop-out", steps: [.hears(1), .dropsOut(1.2), .hears(1)],
            words: [(0.5, 0.5), (2.5, 2.5)], length: 3.2
        ),
        MicTimelineCase(
            name: "drop-outs too short to count one by one",
            steps: Array(repeating: [.hears(0.1), .dropsOut(0.03)], count: 20).flatMap { $0 } + [.hears(1)],
            words: [(3.1, 3.1)], length: 3.6
        ),
        MicTimelineCase(
            name: "a drop-out across the Mac's sleep", steps: [.hears(1), .dropsOut(0.6), .sleeps(600), .dropsOut(0.6), .hears(1)],
            words: [(0.5, 0.5), (2.5, 2.5)], length: 3.2
        ),
        MicTimelineCase(
            name: "buffers that come late in one go", steps: [.hears(1), .heldUp, .hears(2), .catchesUp, .hears(1)],
            words: [(0.5, 0.5), (2, 2), (3.5, 3.5)], length: 4
        ),
        MicTimelineCase(
            name: "a pause and a restart with no stamps at all",
            steps: [
                .stamps(.none), .hears(1), .pause, .hears(3), .resume, .hears(1), .restarts(rate: 24_000, after: 1), .stamps(.none), .hears(2),
            ],
            words: [(0.5, 0.5), (2, nil), (4.5, 1.5), (6.5, 3.5)], length: 4
        ),
        MicTimelineCase(
            name: "stamps from half a minute ago, then true ones",
            steps: [
                .stamps(.off(-35)), .hears(2), .dropsOut(1), .hears(1), .pause, .hears(3), .resume, .hears(1),
                .restarts(rate: 48_000, after: 0.5), .hears(1.5),
            ],
            words: [(0.5, 0.5), (3.5, 3.5), (5, nil), (7.5, 4.5), (9, 6)], length: 6.5
        ),
        MicTimelineCase(
            name: "true stamps, then ones half a minute ahead",
            steps: [.hears(2), .restarts(rate: 48_000, after: 0.5, off: 35), .hears(1.5), .pause, .hears(3), .resume, .hears(1)],
            words: [(0.5, 0.5), (3, 3), (5, nil), (7, 4)], length: 4.5
        ),
        MicTimelineCase(
            name: "a Stop in a gap ends the file with the last buffer", steps: [.hears(1), .dropsOut(3)],
            words: [(0.5, 0.5)], length: 1
        ),
        MicTimelineCase(
            name: "a headset in the ear, turned to calls, taken over by another device, and out again",
            steps: [
                .hears(1), .restarts(rate: 48_000, after: 2.1), .hears(3), .restarts(rate: 24_000, after: 0.9), .hears(2),
                .restarts(rate: 16_000, after: 0.4), .hears(1), .goesAway, .hears(3.7), .comesUp(after: 0.3), .hears(2),
                .restarts(rate: 48_000, after: 0.2), .hears(1),
            ],
            words: [(0.5, 0.5), (3.5, 3.5), (5.5, 5.5), (6.7, 6.7), (11.5, 11.5), (13.3, 13.3)], length: 13.7
        ),
        MicTimelineCase(
            name: "a microphone unplugged at the moment of a pause and back at the moment of the resume",
            steps: [.hears(1), .goesAway, .pause, .hears(0.8), .resume, .comesUp(after: 0.2), .hears(1.2)],
            words: [(0.5, 0.5), (1.4, nil), (2.5, 1.7)], length: 2.2
        ),
        MicTimelineCase(
            name: "a microphone unplugged at the moment of a resume, and gone again at Stop",
            steps: [.hears(1), .pause, .hears(2), .resume, .goesAway, .hears(0.7), .comesUp(after: 0.1), .hears(1), .restarts(rate: 48_000, after: 0.2)],
            words: [(0.5, 0.5), (2, nil), (4, 2)], length: 2.7
        ),
        MicTimelineCase(
            name: "ten quick pauses, three of them in one buffer",
            steps: [.hears(1.01)] + Array(repeating: [.pause, .hears(0.02), .resume, .hears(0.01)], count: 3).flatMap { $0 }
                + Array(repeating: [.pause, .hears(0.13), .resume, .hears(0.17)], count: 7).flatMap { $0 } + [.hears(1)],
            words: [(0.5, 0.5), (3.6, 2.63)], length: 3.23
        ),
        MicTimelineCase(
            name: "a Stop within a tenth of a second of a resume loses that tenth, as any Stop does",
            steps: [.hears(1), .pause, .hears(2.02), .resume, .hears(0.05)], words: [(0.5, 0.5), (2, nil)], length: 1
        ),
        MicTimelineCase(
            name: "the lid closed in a recording, in a pause and in a switch",
            steps: [
                .hears(1), .sleeps(3_600), .hears(1.04), .pause, .sleeps(3_600), .restarts(rate: 48_000, after: 0.4), .hears(0.6), .resume,
                .hears(1), .goesAway, .hears(0.5), .sleeps(3_600), .hears(0.5), .comesUp(after: 0.2), .hears(1.2),
            ],
            words: [(0.5, 0.5), (1.5, 1.5), (3.2, 2.6), (5.2, 4.6)], length: 5.24
        ),
        MicTimelineCase(
            name: "an input with sixteen channels, the voice on its last",
            steps: [.hears(1), .restarts(rate: 48_000, channels: 16, after: 0.5), .hears(1.5), .pause, .hears(1), .resume, .hears(1)],
            words: [(0.5, 0.5), (2, 2), (3, nil), (4, 3)], length: 3.5
        ),
        MicTimelineCase(
            name: "an input that sends only zeros", steps: [.hears(1), .dropsOut(1), .hears(1), .pause, .hears(1), .resume, .hears(1)],
            words: [], length: 4
        ),
        MicTimelineCase(
            name: "a buffer that comes twice is kept, and the next gap makes up for it",
            steps: [.hears(1), .repeats, .hears(1), .dropsOut(1.2), .hears(1)],
            words: [(0.5, 0.5), (1.5, 1.6), (3.5, 3.5)], length: 4.2
        ),
        MicTimelineCase(
            name: "stamps that jump back and ahead in mid-take",
            steps: [
                .hears(1), .stamps(.off(-0.4)), .hears(1), .pause, .hears(1), .resume, .hears(1), .stamps(.off(7)), .hears(1), .dropsOut(0.6),
                .hears(1),
            ],
            words: [(0.5, 0.5), (1.5, 1.5), (2.5, nil), (3.5, 2.5), (4.5, 3.5), (6.2, 5.2)], length: 5.6
        ),
        MicTimelineCase(
            name: "stamps that are zero, with a resume a thousandth of a second before a buffer comes",
            steps: [.stamps(.zero), .hears(1), .pause, .hears(1.999), .resume, .hears(3.001)],
            words: [(0.5, 0.5), (3.5, 1.501), (5.5, 3.501)], length: 4.001
        ),
        MicTimelineCase(
            name: "stamps that stand still, with the same resume",
            steps: [.hears(0.5), .stamps(.standing), .hears(0.5), .pause, .hears(1.999), .resume, .hears(3.001)],
            words: [(0.5, 0.5), (3.5, 1.501), (5.5, 3.501)], length: 4.001
        ),
        MicTimelineCase(
            name: "stamps that stand still from an engine's first buffer, which came in a pause",
            steps: [
                .hears(1), .pause, .hears(1), .restarts(rate: 48_000, after: 1), .hears(1.15), .stamps(.standing), .resume, .hears(1),
            ],
            words: [(0.5, 0.5), (3.2, 1.05), (3.6, 1.45)], length: 1.95
        ),
        MicTimelineCase(
            name: "stamps that fall back a little right after a resume",
            steps: [.hears(1), .pause, .hears(9.997), .resume, .hears(0.003), .stamps(.off(-0.045)), .hears(3)],
            words: [(0.5, 0.5), (11.5, 1.503), (13.5, 3.503)], length: 4.003
        ),
        MicTimelineCase(
            name: "stamps always half a second early: no sound is lost at a resume, but its time is off by as much",
            steps: [.dropsOut(1), .stamps(.off(-0.5)), .hears(1), .pause, .hears(1), .resume, .hears(1)],
            words: [(1.5, 0.5), (2.5, nil), (3.03, 1.53), (3.5, 2)], length: 2.5, misplaced: -0.5
        ),
        MicTimelineCase(
            name: "stamps from half a minute ago, then another microphone with true ones whose first buffers come late",
            steps: [.stamps(.off(-35)), .hears(1), .restarts(rate: 48_000, after: 0.5), .heldUp, .hears(3), .catchesUp, .hears(1)],
            words: [(0.5, 0.5), (1.7, 1.7), (4.4, 4.4)], length: 5
        ),
    ]
}

@Suite("Microphone on the take's clock")
struct MicTimelineTests {
    @Test("a word lands where it was said, pauses left out, whatever happened to the sound before it", .timeLimit(.minutes(1)),
          arguments: MicTimelineCase.all)
    func wordsLandWhereTheyWereSaid(_ one: MicTimelineCase) async throws {
        let (file, misplaced) = try await ScriptedTake(words: one.words.map(\.said)).run(one.steps)

        let expected = one.words.compactMap(\.lands), found = ScriptedTake.words(in: file)
        #expect(found.count == expected.count && zip(found, expected).allSatisfy { abs($0 - $1) <= 0.02 }, "\(found), not \(expected)")
        #expect(abs(Double(file.count) / 16_000 - one.length) <= 0.02, "\(Double(file.count) / 16_000) s, not \(one.length)")
        #expect(abs(misplaced - one.misplaced) <= 0.02, "the track is placed \(misplaced) s from where it starts")
    }

    @Test("what a person muted isn't heard and the rest is, whatever the stamps say", .timeLimit(.minutes(1)), arguments: [0.0, -35, 35])
    func muteFollowsTheBelievedStamp(off: Double) async throws {
        let words = [0.5, 0.92, 1.02, 1.5, 1.92, 2.02, 2.5]
        let (file, _) = try await ScriptedTake(words: words).run([.stamps(.off(off)), .hears(1), .mutes, .hears(1), .unmutes, .hears(1)])

        let expected = words.filter { !(1.0..<2.0).contains($0) }, found = ScriptedTake.words(in: file)
        #expect(found.count == expected.count && zip(found, expected).allSatisfy { abs($0 - $1) <= 0.01 }, "\(found), not \(expected)")
    }

    @Test("a clock that runs 110 millionths fast or slow is no gap in ten hours, and a drop-out after them is filled as long as it was",
          arguments: [-110e-6, 110e-6])
    func driftIsNoGap(drift: Double) throws {
        let timeline = HostTimeline()
        // At 44.1 kHz a buffer isn't a whole number of ticks.
        let seconds = 4_096 / 44_100.0
        let length = AVAudioTime.hostTime(forSeconds: seconds), start = AVAudioTime.hostTime(forSeconds: 10)
        func place(at seconds: Double, isNewEngine: Bool = false) -> HostTimeline.Place {
            let stamp = start + AVAudioTime.hostTime(forSeconds: seconds)
            let buffer = MicHandover(stamp: stamp, length: length, arrival: stamp + length, heldUp: 0, smallestDelay: 0, earlier: 0)
            return timeline.place(buffer, isNewEngine: isNewEngine)
        }
        let step = seconds * (1 - drift), buffers = Int(36_000 / seconds)
        for index in 0..<buffers {
            let placed = place(at: Double(index) * step, isNewEngine: index == 0)
            try #require(placed.gap == nil && placed.pausedParts.isEmpty, "buffer \(index)")
        }
        let gap = try #require(place(at: Double(buffers) * step + 1.2).gap)
        #expect(abs(gap.wallSeconds - 1.2) <= 0.001, "\(gap)")
    }

    /// By hand, a long run: `PAROLA_MIC_TAKES=100000 PAROLA_MIC_SEED=7 swift test --filter MicTimelineTests`.
    @Test("in hundreds of random takes no sound is lost, none comes from a pause, and all of it is where it was said", .timeLimit(.minutes(10)))
    func randomTakes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let takes = environment["PAROLA_MIC_TAKES"].flatMap(Int.init) ?? 500
        let first = environment["PAROLA_MIC_SEED"].flatMap(UInt64.init) ?? 0
        try await withThrowingTaskGroup(of: Void.self) { group in
            for lane in 0..<4 {
                group.addTask {
                    for index in stride(from: lane, to: takes, by: 4) {
                        let take = RandomTake(seed: first + UInt64(index))
                        let (file, placedAt) = try await take.recorded()
                        let faults = take.faults(in: file, placedAt: placedAt)
                        #expect(faults.isEmpty, "seed \(take.seed): \(faults.joined(separator: "; "))")
                        guard faults.isEmpty else { return }
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}

/// A take with random gaps, pauses, restarts, sleeps, late bursts and jitter, some of them at the same moment. The input's level is
/// the time, so the file says of every sample when it was heard.
private struct RandomTake: Sendable {
    struct Buffer {
        var heard: Range<Double>
        /// Nil stands for a zero.
        var stamp: Double?
        var engine: Int
    }

    enum Event {
        case buffer(Buffer), pause, resume, sleep, goesAway, comesUp
    }

    private enum Stamps {
        case honest, wrong, standing, zero
    }

    private static let length = 20.0
    private static let rates = [16_000.0, 24_000, 44_100, 48_000]
    private static let jitter = 0.005
    let seed: UInt64
    /// How far a cut may be off: by the jitter of a stamp, or by a gap too short to fill when the stamp was wrong.
    private let cut: Double
    /// How far sound may be from its place: by a gap too short to fill, and by one more for each time the stamps jump.
    private let leeway: Double
    /// The cut's with what a converter blurs on either side of it.
    private var edge: Double { cut + 0.008 }
    private var pauses: [Range<Double>] = []
    private var events: [(at: Double, event: Event)] = []
    private var engineRates: [Double] = []

    init(seed: UInt64) {
        self.seed = seed
        var random = SeededRandom(seed: seed)
        func within(_ range: Range<Double>) -> Double { .random(in: range, using: &random) }
        func chance(_ share: Double) -> Bool { within(0..<1) < share }
        func moments(_ most: Int) -> [Double] {
            (0..<Int.random(in: 0...most, using: &random)).map { _ in within(0.5..<(Self.length - 1)) }.sorted()
        }
        if chance(0.1) {
            var at = within(1..<10)
            for _ in 0..<10 {
                pauses.append(at..<(at + within(0.01..<0.3)))
                at = pauses.last!.upperBound + within(0.01..<0.3)
            }
        } else {
            for from in moments(4) where from > (pauses.last?.upperBound ?? 0) + 0.2 {
                pauses.append(from..<(from + within(chance(0.3) ? 0.02..<0.3 : 0.3..<5)))
            }
        }
        // Only an input that isn't held up can have wrong stamps here: with both, nothing tells how late a buffer is.
        let bursts = moments(3).map { $0..<($0 + within(0.2..<3)) }
        let stamps: Stamps = bursts.isEmpty ? [.honest, .honest, .wrong, .wrong, .standing, .zero].randomElement(using: &random)! : .honest
        let wrongStamps = stamps == .wrong, delay = stamps == .honest && chance(0.5) ? within(0..<0.23) : 0
        cut = stamps == .honest ? 0.006 : 0.06
        leeway = stamps == .honest ? 0.06 : 0.2
        // A smaller lie can pass for a buffer heard since its engine was asked for.
        func lie() -> Double { within(8..<40) * (chance(0.5) ? 1 : -1) }
        var restarts: [Range<Double>] = []
        for from in moments(3) {
            var at = from
            if chance(0.4), let pause = pauses.randomElement(using: &random) { at = chance(0.5) ? pause.lowerBound : pause.upperBound }
            if at > (restarts.last?.upperBound ?? 0) + 0.1 { restarts.append(at..<(at + (chance(0.5) ? 0.001 : within(0.1..<4)))) }
        }
        // Nothing tells of a gap in an input whose stamps say nothing.
        let dropsOut = chance(0.5) && (stamps == .honest || stamps == .wrong) ? 0.02 : 0
        var opened = 0.0
        for engine in 0...restarts.count {
            let end = engine < restarts.count ? min(restarts[engine].lowerBound, Self.length) : Self.length
            let rate = Self.rates.randomElement(using: &random)!
            engineRates.append(rate)
            let length = [0.1, 4_096 / rate, 0.02].randomElement(using: &random)! * (1 + within(-1e-4..<1e-4))
            var start = opened + within(0.05..<(chance(0.3) ? 3 : 0.4)), lastArrival = opened
            var off = wrongStamps && chance(0.5) ? lie() : 0, standing: Double?
            while true {
                if chance(dropsOut) {
                    start += within(chance(0.5) ? 0.004..<0.045 : 0.06..<1.4)
                } else if wrongStamps, chance(0.002) {
                    off = lie()
                }
                var arrival = start + length + delay + within(0.005..<0.02)
                for burst in bursts where burst.contains(arrival) { arrival = burst.upperBound }
                arrival = max(arrival, lastArrival + 1e-5)
                guard arrival < end else { break }
                lastArrival = arrival
                let told = start + off + within(-Self.jitter..<Self.jitter)
                if stamps == .standing { standing = standing ?? told }
                let buffer = Buffer(heard: start..<(start + length), stamp: stamps == .zero ? nil : standing ?? told, engine: engine)
                events.append((arrival, .buffer(buffer)))
                start += length
            }
            guard engine < restarts.count, restarts[engine].upperBound < Self.length else { break }
            opened = restarts[engine].upperBound
            events += [(end, .goesAway), (opened, .comesUp)]
        }
        for pause in pauses { events += [(pause.lowerBound, .pause), (pause.upperBound, .resume)] }
        for moment in moments(2) { events.append((moment, .sleep)) }
        events = events.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    /// What the capture makes of it. With pauses each buffer is written before the next event, as one still queued at a pause is lost.
    func recorded() async throws -> (file: [Float], placedAt: Double) {
        let hardware = FakeMicHardware(formats: engineRates.map { AVAudioFormat(standardFormatWithSampleRate: $0, channels: 1)! })
        let record = SinkRecord()
        hardware.useManualTime()
        // Behind the real clock, so no moment of the take lies ahead of it.
        hardware.advance(.seconds(-60))
        let origin = hardware.hostTime(before: .zero)
        let mic = MicAudioSource.sampling(into: record.sink, on: hardware)
        try await mic.start()
        var now = 0.0, paused = false, restart: (engine: DispatchSemaphore, task: Task<Void, any Error>)?
        for (at, event) in events {
            hardware.advance(.seconds(at - now))
            now = at
            switch event {
            case .buffer(let one):
                let format = hardware.engines[one.engine].hardwareFormat
                let frames = AVAudioFrameCount(((one.heard.upperBound - one.heard.lowerBound) * format.sampleRate).rounded())
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
                buffer.frameLength = frames
                var first = Self.level(at: one.heard.lowerBound), step = Float(1 / format.sampleRate / 40)
                vDSP_vramp(&first, &step, buffer.floatChannelData![0], 1, vDSP_Length(frames))
                let stamp = one.stamp.map { stamp in
                    let shift = AVAudioTime.hostTime(forSeconds: abs(stamp))
                    return stamp < 0 ? origin - min(origin, shift) : origin + shift
                }
                let before = ContinuousClock.now
                hardware.engines[one.engine].deliver(buffer, hostTime: stamp ?? 0)
                if !paused, !pauses.isEmpty { await mic.hasTaken(since: before) }
            case .pause:
                paused = true
                await mic.setPaused(true)
            case .resume:
                paused = false
                await mic.setPaused(false)
            case .sleep:
                hardware.sleep(.seconds(3_600))
            case .goesAway:
                restart = await mic.beginsRestart(on: hardware)
            case .comesUp:
                restart?.engine.signal()
                try await restart?.task.value
            }
        }
        await pollUntil("the first buffer to be written") { mic.levelMeter.firstReadingAt != nil }
        let placed = mic.levelMeter.firstReadingAt.map { MicAudioSource.instant(ofHostTime: origin).duration(to: $0) / .seconds(1) }
        await mic.cancel()
        return (record.samples.value, placed ?? .infinity)
    }

    private static func level(at moment: Double) -> Float { Float(0.1 + moment / 40) }

    /// The simple model: a sample heard at a moment sits at that moment less the pauses before it, counted from the first one written,
    /// and the moment the app places the track at is that of the file's start.
    func faults(in file: [Float], placedAt: Double) -> [String] {
        func place(_ moment: Double) -> Double { moment - pauses.reduce(0) { $0 + max(0, min(moment, $1.upperBound) - $1.lowerBound) } }
        var faults: [String] = [], origin: Double?, farthest = 0.0, last = 0.0
        let runs = Self.runs(in: file)
        for run in runs {
            if run.heard.lowerBound < last - edge { faults.append("sound of \(run.heard.lowerBound) s after that of \(last)") }
            last = run.heard.upperBound
            let inner = (run.heard.lowerBound + cut)..<max(run.heard.lowerBound + cut, run.heard.upperBound - cut)
            if let pause = pauses.first(where: { $0.overlaps(inner) && !$0.clamped(to: inner).isEmpty }) { faults.append("sound from the pause \(pause)") }
            for (moment, position) in [(run.heard.lowerBound, run.start), (run.heard.upperBound, run.start + run.length)] {
                if origin == nil { origin = place(moment) - position }
                farthest = max(farthest, abs(position - place(moment) + origin!))
            }
        }
        if let origin, abs(place(placedAt) - origin) > leeway { faults.append("the track is placed \(place(placedAt) - origin) s off") }
        if farthest > leeway { faults.append("sound \(farthest) s from its place") }
        var next = 0
        for case (let at, .buffer(let buffer)) in events where !pauses.contains(where: { $0.contains(at) }) {
            for moment in stride(from: buffer.heard.lowerBound + edge, to: buffer.heard.upperBound, by: 0.004) {
                if pauses.contains(where: { moment > $0.lowerBound - edge && moment < $0.upperBound + edge }) { continue }
                while next < runs.count, runs[next].heard.upperBound + edge < moment { next += 1 }
                guard next < runs.count, runs[next].heard.lowerBound - edge <= moment else { return faults + ["the sound of \(moment) s is lost"] }
            }
        }
        return faults
    }

    /// The stretches of the file in which time runs on, to a millisecond, and when each was heard.
    private static func runs(in file: [Float]) -> [(start: Double, length: Double, heard: Range<Double>)] {
        let step = 16, rise = Float(step) / 16_000 / 40
        var runs: [(start: Double, length: Double, heard: Range<Double>)] = [], first: Int?
        func heard(_ index: Int) -> Double { (Double(file[index]) - 0.1) * 40 }
        for index in stride(from: 0, to: file.count, by: step) {
            // A converter's ripple next to a cut is far more than a millisecond's rise, or looks like one for a moment.
            let runsOn = index + step < file.count && abs(file[index + step] - file[index] - rise) < rise / 2
            if runsOn {
                first = first ?? index
            } else if let begin = first {
                if index - begin > 2 * step { runs.append((Double(begin) / 16_000, Double(index - begin) / 16_000, heard(begin)..<heard(index))) }
                first = nil
            }
        }
        return runs
    }
}

/// SplitMix64, so a seed gives the same take on every Mac.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0xD134_2543_DE82_EF95 &+ 0x0123_4567
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
