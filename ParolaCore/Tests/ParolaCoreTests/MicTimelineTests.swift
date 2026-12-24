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
        /// From now on the engine's stamps are off by this much more.
        case stampsJump(Double)
        /// The Mac is too busy to hand anything over, until it catches up in one go.
        case heldUp, catchesUp
        case sleeps(Double)
        case mutes, unmutes
    }

    static let wordLength = 0.06
    private static let grid = 0.1

    private let hardware = FakeMicHardware(formats: [.builtInMic])
    private let record = SinkRecord()
    private let mute = CaptureMute()
    private let mic: MicAudioSource
    private let words: [Double]
    private let stamped: Bool
    private let start: UInt64
    private var off: Double
    private var now = 0.0
    private var next = 0.0
    private var paused = false
    private var held: [(buffer: AVAudioPCMBuffer, stamp: UInt64)]?
    private var latest: (buffer: AVAudioPCMBuffer, stamp: UInt64)?
    private var restart: (engine: DispatchSemaphore, task: Task<Void, any Error>)?

    init(words: [Double], stamped: Bool, off: Double) {
        self.words = words
        self.stamped = stamped
        self.off = off
        hardware.useManualTime()
        // Behind the real clock, so no moment of the take lies ahead of it.
        hardware.advance(.seconds(-60))
        start = hardware.hostTime(before: .zero)
        mic = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: nil, sink: record.sink, captureMute: mute, hardware: hardware.hardware, watch: nil
        )
    }

    func run(_ steps: [Step]) async throws -> [Float] {
        try await mic.start()
        for step in steps { try await take(step) }
        await mic.cancel()
        return record.samples.value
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
            self.off = off
            next = now + after
        case .goesAway:
            restart = await mic.beginsRestart(on: hardware)
            next = .infinity
        case .comesUp(let after):
            restart?.engine.signal()
            try await restart?.task.value
            next = now + after
        case .repeats:
            if let latest { await deliver(latest.buffer, stamp: latest.stamp) }
        case .stampsJump(let seconds):
            off += seconds
        case .heldUp:
            held = []
        case .catchesUp:
            let late = held ?? []
            held = nil
            for one in late { await deliver(one.buffer, stamp: one.stamp) }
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
        let base = hostTime(begin), shift = AVAudioTime.hostTime(forSeconds: abs(off))
        let stamp = off < 0 ? base - min(base, shift) : base + shift
        latest = (buffer, stamp)
        if held != nil { held?.append((buffer, stamp)) } else { await deliver(buffer, stamp: stamp) }
    }

    private func deliver(_ buffer: AVAudioPCMBuffer, stamp: UInt64) async {
        let before = ContinuousClock.now
        guard hardware.latest?.deliver(buffer, hostTime: stamp, untimed: !stamped) == true, !paused else { return }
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
    var stamped = true
    /// How far off the first engine's stamps are.
    var off = 0.0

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
            steps: [.hears(1), .pause, .hears(3), .resume, .hears(1), .restarts(rate: 24_000, after: 1), .hears(2)],
            words: [(0.5, 0.5), (2, nil), (4.5, 1.5), (6.5, 3.5)], length: 4, stamped: false
        ),
        MicTimelineCase(
            name: "stamps from half a minute ago, then true ones",
            steps: [.hears(2), .dropsOut(1), .hears(1), .pause, .hears(3), .resume, .hears(1), .restarts(rate: 48_000, after: 0.5), .hears(1.5)],
            words: [(0.5, 0.5), (3.5, 3.5), (5, nil), (7.5, 4.5), (9, 6)], length: 6.5, off: -35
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
                .hears(1), .stampsJump(-0.4), .hears(1), .pause, .hears(1), .resume, .hears(1), .stampsJump(7), .hears(1), .dropsOut(0.6), .hears(1),
            ],
            words: [(0.5, 0.5), (1.5, 1.5), (2.5, nil), (3.5, 2.5), (4.5, 3.5), (6.2, 5.2)], length: 5.6
        ),
    ]
}

@Suite("Microphone on the take's clock")
struct MicTimelineTests {
    @Test("a word lands where it was said, pauses left out, whatever happened to the sound before it", .timeLimit(.minutes(1)),
          arguments: MicTimelineCase.all)
    func wordsLandWhereTheyWereSaid(_ one: MicTimelineCase) async throws {
        let take = ScriptedTake(words: one.words.map(\.said), stamped: one.stamped, off: one.off)
        let file = try await take.run(one.steps)

        let expected = one.words.compactMap(\.lands), found = ScriptedTake.words(in: file)
        #expect(found.count == expected.count && zip(found, expected).allSatisfy { abs($0 - $1) <= 0.02 }, "\(found), not \(expected)")
        #expect(abs(Double(file.count) / 16_000 - one.length) <= 0.02, "\(Double(file.count) / 16_000) s, not \(one.length)")
    }

    @Test("a clock that runs 110 millionths fast or slow is no gap in ten hours, and a drop-out after them is filled as long as it was",
          arguments: [-110e-6, 110e-6])
    func driftIsNoGap(drift: Double) throws {
        let timeline = HostTimeline()
        // At 44.1 kHz a buffer isn't a whole number of ticks.
        let seconds = 4_096 / 44_100.0
        let length = AVAudioTime.hostTime(forSeconds: seconds), start = AVAudioTime.hostTime(forSeconds: 10)
        func place(at seconds: Double, isNewEngine: Bool = false) -> HostTimeline.Place? {
            let stamp = start + AVAudioTime.hostTime(forSeconds: seconds)
            return timeline.place(stamp: stamp, length: length, arrival: stamp + length, earliest: 0, isNewEngine: isNewEngine)
        }
        let step = seconds * (1 - drift), buffers = Int(36_000 / seconds)
        for index in 0..<buffers {
            let placed = try #require(place(at: Double(index) * step, isNewEngine: index == 0))
            try #require(placed.gap == nil && placed.pausedParts.isEmpty, "buffer \(index)")
        }
        let gap = try #require(place(at: Double(buffers) * step + 1.2)?.gap)
        #expect(abs(gap.wallSeconds - 1.2) <= 0.001, "\(gap)")
    }
}
