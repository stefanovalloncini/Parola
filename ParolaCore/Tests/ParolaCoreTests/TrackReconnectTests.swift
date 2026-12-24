#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Recording health")
struct TrackReconnectTests {
    private static let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private static let built = TrackSignature(device: 7, sampleRate: 48_000, channels: 2)

    @Test("a tap that stops sending is reconnected once, and the new tap writes the stretch it missed as silence of its length", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func stallReconnectsOnceAndFillsTheGap() async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let written = OSAllocatedUnfairLock(initialState: [Float]())
        let writer = CaptureFileWriter { buffer in
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
            written.withLock { $0.append(contentsOf: samples) }
        }
        let time = ManualTime()
        let timeline = TapTimeline(now: { time.now })
        let pulse = TapPulse()
        let first = try Self.handler(on: format, writer: writer, pulse: pulse, timeline: timeline)
        try Self.feed(first, seconds: 1, in: format, time: time)

        // The tap the reconnect builds, which hears nothing until it is fed.
        let rebuilt = try Self.handler(on: format, writer: writer, pulse: pulse, timeline: timeline)
        let clock = TestClock()
        let watch = TrackReconnect.Watch(clock: clock)
        let reconnects = Awaitable(0)
        let track = TrackReconnect(watch: watch, pulse: pulse, current: { Self.built }) { _ in
            reconnects.increment()
            return Self.built
        }
        await track.start(builtOn: Self.built)
        time.advance(.seconds(2))
        for _ in 0..<watch.stallTicks(after: 0) {
            await clock.waitForSleeper()
            clock.advance(by: watch.tick)
        }
        await reconnects.wait(atLeast: 1, "the reconnect after the stall")
        try Self.feed(rebuilt, seconds: 1, in: format, time: time)
        for _ in 0..<watch.stallTicks(after: 0) - 1 {
            await clock.waitForSleeper()
            clock.advance(by: watch.tick)
        }
        await track.stop()

        #expect(reconnects.value == 1)
        let samples = written.withLock { $0 }
        try #require(abs(samples.count - 64_000) < 800, "a second, the two-second stretch, a second: got \(samples.count) frames")
        #expect(samples[16_500..<47_500].allSatisfy { $0 == 0 }, "the missed stretch is silence")
        #expect(samples[48_500...].contains { $0 != 0 }, "what the new tap heard comes after it")
    }

    @Test("an app that plays nothing for a while, at first or later, on one tap or across taps, leaves its file as long as the take and the live text hearing both sides at once",
          arguments: [[0, 1.5], [0, 20], [0, 40], [0, 300], [0, 40, 40, 1.5], [0, 3_600], [45, 40]], [false, true])
    @available(macOS 14.2, *)
    func quietAppKeepsTheTakesTime(quiet: [Double], rebuilds: Bool) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let sizes = OSAllocatedUnfairLock(initialState: (total: 0, largest: 0))
        // The last second and a half of the mix, so an hour isn't kept, and how much of it there was.
        let heard = OSAllocatedUnfairLock(initialState: (last: [Float](), total: 0))
        let feed = LiveTakeFeed()
        feed.attach { chunk in heard.withLock { $0 = (($0.last + chunk).suffix(24_000), $0.total + chunk.count) } }
        let writer = CaptureFileWriter { buffer in
            let frames = Int(buffer.frameLength)
            sizes.withLock { $0 = ($0.total + frames, max($0.largest, frames)) }
        }
        writer.setTee(feed.mac)
        let time = HostTimeline(oneApp: true)
        func makeTap() throws -> TapHandler { try Self.handler(on: format, writer: writer, pulse: TapPulse(), timeline: nil, hostTimeline: time) }
        var tap = try makeTap()
        let take = quiet.reduce(0) { $0 + $1 + 1 }
        let now = AudioGetCurrentHostTime()
        // The take lies in the past, and a Mac that has just started has no hour of it.
        guard now > Self.host(take + 60) else { return }
        let start = now - Self.host(take + 60)
        ProcessTapAudioSource.begin(time, meter: LevelMeter(), writer: writer, format: Self.output, at: start)
        let margin = ProcessTapAudioSource.quietMargin / .seconds(1)
        var tenths = 0, longestWait = 0
        /// Tenths of a second in which your side always sends, a level of its own, and the app only while it plays.
        func run(_ seconds: Double, plays: Bool) throws {
            for _ in 0..<Int((seconds * 10).rounded()) {
                let now = start + Self.host(Double(tenths) / 10)
                if plays {
                    try Self.feed(tap, tenth: now, in: format)
                } else {
                    ProcessTapAudioSource.writeQuiet(in: time, upTo: now - Self.host(margin), to: writer, format: Self.output)
                }
                feed.mic([Float](repeating: 0.2, count: 1_600))
                tenths += 1
                longestWait = max(longestWait, tenths * 1_600 - heard.withLock { $0.total })
            }
        }

        for stretch in quiet {
            try run(stretch, plays: false)
            if rebuilds { tap = try makeTap() }
            try run(1, plays: true)
        }

        #expect(abs(sizes.withLock { $0.total } - Int(take * 16_000)) < 400, "\(take) s of take")
        #expect(sizes.withLock { $0.largest } <= 16_384, "never more than a second of silence at once")
        #expect(longestWait <= 8_000, "your side never waits for a quiet app, but \(longestWait) frames did")
        let last = heard.withLock { Array($0.last.suffix(8_000)) }, mean = last.reduce(0, +) / Float(last.count)
        #expect(abs(mean) > 0.05, "the live text hears you after the quiet")
        #expect((last.map { abs($0 - mean) }.max() ?? 0) > 0.05, "and the app")
    }

    @Test("buffers a busy Mac hands over seconds late still land where they were heard, and push nothing out of its place")
    @available(macOS 14.2, *)
    func lateBuffersKeepTheirPlace() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let written = OSAllocatedUnfairLock(initialState: 0)
        let writer = CaptureFileWriter { buffer in
            let frames = Int(buffer.frameLength)
            written.withLock { $0 += frames }
        }
        let time = HostTimeline(oneApp: true)
        let tap = try Self.handler(on: format, writer: writer, pulse: TapPulse(), timeline: nil, hostTimeline: time)
        let start = AudioGetCurrentHostTime() - Self.host(120)
        ProcessTapAudioSource.begin(time, meter: LevelMeter(), writer: writer, format: Self.output, at: start)
        /// Buffers of 512 frames, as a tap sends them, which never convert to a round number.
        func hear(from: Double, to: Double) throws {
            let length = 512 / format.sampleRate
            for index in Int((from / length).rounded(.up))..<Int((to / length).rounded(.up)) {
                try Self.send(tap, frames: 512, at: start + Self.host(Double(index) * length), in: format)
            }
        }
        /// The silence written while nothing is handed over.
        func wait(from: Double, to: Double) {
            for tenth in Int(from * 10)..<Int(to * 10) {
                let now = start + Self.host(Double(tenth) / 10)
                ProcessTapAudioSource.writeQuiet(in: time, upTo: now - Self.host(ProcessTapAudioSource.quietMargin / .seconds(1)), to: writer, format: Self.output)
            }
        }

        try hear(from: 0, to: 10)
        wait(from: 10, to: 13)
        try hear(from: 10, to: 15)
        #expect(abs(written.withLock { $0 } - 15 * 16_000) < 400)

        // Later than the silence waits: what comes too late is left out, and the rest lands in its place.
        wait(from: 15, to: 27)
        try hear(from: 15, to: 60)
        #expect(abs(written.withLock { $0 } - 60 * 16_000) < 400)
    }

    @Test("holes too short to fill add up to silence that is, and stamps that only jitter add none", arguments: [0.03, 0.09, 0])
    func shortHolesAddUp(hole: Double) {
        let time = HostTimeline(oneApp: true)
        let now = AudioGetCurrentHostTime()
        guard now > Self.host(8_000) else { return }
        let start = now - Self.host(8_000)
        time.begin(at: start)
        var at = 0.0, holes = 0.0, filled = 0.0
        for buffer in 0..<90_000 {
            if hole > 0, buffer > 0, buffer.isMultiple(of: 100) { holes += hole }
            at = Double(buffer) / 100 + holes
            let stamp = at + (buffer.isMultiple(of: 2) ? 0.004 : 0)
            filled += (time.gap(from: start + Self.host(stamp), to: start + Self.host(stamp + 0.01)) ?? .zero) / .seconds(1)
        }
        #expect(abs(filled - holes) <= 0.11, "\(filled) s of silence for \(holes) s of holes")
    }

    @Test("a take stopped before its app played anything holds nothing; one whose app speaks at once starts when the tap opened",
          .timeLimit(.minutes(1)), arguments: [false, true])
    @available(macOS 14.2, *)
    func shortTakes(speaks: Bool) async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let source = ProcessTapAudioSource(processObjects: [1])
        let url = try #require(await source.inFlightURL())
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try ProcessTapAudioSource.makeWriter(outputFormat: Self.output, outputURL: url, sink: nil, tee: CaptureTee())
        let meter = source.levelMeter
        let tap = try Self.handler(on: format, writer: writer, pulse: TapPulse(), timeline: nil, hostTimeline: source.takeTime) { meter.record($0) }
        let opening = AudioGetCurrentHostTime()
        await source.adoptRunningTap(tap)
        let opened = AudioGetCurrentHostTime()
        try await Task.sleep(for: .milliseconds(400))
        let spokenAt = AudioGetCurrentHostTime() - Self.host(0.1)
        var startedAt: ContinuousClock.Instant?
        if speaks {
            try Self.feed(tap, tenth: spokenAt, in: format)
            let heardFrom = try #require(meter.firstReadingAt)
            let slack = Duration.milliseconds(20)
            #expect(heardFrom >= MicAudioSource.instant(ofHostTime: opening) - slack, "the take's clock starts with the tap")
            #expect(heardFrom <= MicAudioSource.instant(ofHostTime: opened) + slack, "the take's clock starts with the tap")
            startedAt = heardFrom
        }
        _ = try await source.prepare()
        let length = Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime() - opening)) / 1e9

        let file = try AVAudioFile(forReading: url)
        if speaks {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
            let first = Double(try #require(samples.firstIndex { abs($0) > 0.01 })) / 16_000
            let spoken = try #require(startedAt).duration(to: MicAudioSource.instant(ofHostTime: spokenAt)) / .seconds(1)
            #expect(abs(first - spoken) < 0.1, "and the sound sits where it was heard")
        } else if length < 1.4 {
            // A Mac so busy that this took longer made a take of it.
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? .max <= RecordingScratch.emptyTakeBytes)
        }
    }

    @Test("a take whose app is quiet at first, across a pause and up to Stop has a file from its start to its Stop, less the pause",
          .timeLimit(.minutes(1)), arguments: [true, false])
    @available(macOS 14.2, *)
    func quietAtTheEdges(resumes: Bool) async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let source = ProcessTapAudioSource(processObjects: [1])
        let url = try #require(await source.inFlightURL())
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try ProcessTapAudioSource.makeWriter(outputFormat: Self.output, outputURL: url, sink: nil, tee: CaptureTee())
        let tap = try Self.handler(on: format, writer: writer, pulse: TapPulse(), timeline: nil, hostTimeline: source.takeTime)
        let opened = AudioGetCurrentHostTime()
        await source.adoptRunningTap(tap)

        let startsAt = try #require(source.levelMeter.keepsTimeFrom)
        #expect(abs(MicAudioSource.instant(ofHostTime: opened).duration(to: startsAt) / .seconds(1)) < 0.1, "the take's clock starts where the tap opened")
        try await Task.sleep(for: .milliseconds(1_800))
        await source.setPaused(true)
        let pausedAt = AudioGetCurrentHostTime()
        try await Task.sleep(for: .milliseconds(400))
        if resumes { await source.setPaused(false) }
        let resumedAt = AudioGetCurrentHostTime()
        try await Task.sleep(for: .milliseconds(200))
        _ = try await source.prepare()

        let stoppedAt = resumes ? AudioGetCurrentHostTime() : pausedAt, skipped = resumes ? resumedAt - pausedAt : 0
        let elapsed = Double(AudioConvertHostTimeToNanos(stoppedAt - opened - skipped)) / 1e9
        let file = Double(try AVAudioFile(forReading: url).length) / 16_000
        #expect(file > 1.7 && file <= elapsed + 0.01 && elapsed - file < 0.25, "\(file) s of file for \(elapsed) s of take")
        let end = try #require(source.levelMeter.endedAt)
        #expect(!resumes || abs(end.duration(to: MicAudioSource.instant(ofHostTime: stoppedAt)) / .seconds(1)) < 0.1, "it ends at the Stop, not at its last reading")
    }

    @Test("a stop while a reconnect is under way returns at once, and nothing reconnects after it", .timeLimit(.minutes(1)))
    func stopWinsOverAReconnect() async throws {
        let clock = TestClock()
        let watch = TrackReconnect.Watch(clock: clock)
        let gate = UninterruptibleGate()
        let reconnects = Awaitable(0)
        let returned = TestSignal()
        let track = TrackReconnect(watch: watch, pulse: TapPulse(), current: { Self.built }) { _ in
            reconnects.increment()
            await gate.wait()
            returned.fire()
            return Self.built
        }
        await track.start(builtOn: Self.built)
        await track.poke(.restarted)
        await clock.waitForSleeper(count: 2)
        clock.advance(by: watch.settle)
        await gate.arrivals.wait(atLeast: 1, "the reconnect to start")

        let stopping = GuardedTask { await track.stop() }
        _ = try await stopping.value("the stop to return while the reconnect still waits")
        await track.poke(.changed)
        gate.open()
        await returned.wait("the reconnect to return")
        await clock.waitForNoSleepers("the watch and any settle to end")
        clock.advance(by: .seconds(60))

        #expect(reconnects.value == 1)
        #expect(clock.sleeperCount == 0)
    }

    @Test("a microphone that sends only zeros reads as silent, not stopped, is never restarted, and reads as sending once sound comes", .timeLimit(.minutes(1)))
    func allZerosWarnsWithoutARestart() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("parola-mic-zeros-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        try await mic.start()
        let engine = try #require(hardware.latest)
        let start = ContinuousClock.now
        let micWatch = MicWatch(clock: clock)
        for _ in 0..<(micWatch.firstBufferTicks + 2 * micWatch.stallTicks) {
            engine.deliver(engine.tone(amplitude: 0))
            await clock.waitForSleeper()
            clock.advance(by: micWatch.tick)
        }
        await pollUntil("the zeros to be metered") { mic.levelMeter.firstReadingAt != nil }
        try await Task.sleep(for: .milliseconds(150))
        let lastZeros = ContinuousClock.now
        engine.deliver(engine.tone(amplitude: 0))
        await pollUntil("the latest zeros to be metered") { (mic.levelMeter.lastReadingAt ?? start) >= lastZeros }
        let read = try #require(mic.levelMeter.lastReadingAt)

        let limit = Duration.milliseconds(100)
        #expect(TrackHealth.of(mic.levelMeter, since: start, limit: limit, firstBufferLimit: .seconds(5), now: read) == .allZeros)
        #expect(hardware.engines.count == 1, "zeros are an input cut off, not one that stopped: nothing restarts")

        engine.deliver(engine.tone())
        await pollUntil("the sound to be metered") { mic.levelMeter.lastSignalAt != nil }
        let heard = try #require(mic.levelMeter.lastReadingAt)
        #expect(TrackHealth.of(mic.levelMeter, since: start, limit: limit, firstBufferLimit: .seconds(5), now: heard) == .sending)
        await mic.cancel()
    }

    @available(macOS 14.2, *)
    private static func handler(
        on format: AVAudioFormat, writer: CaptureFileWriter, pulse: TapPulse, timeline: TapTimeline?, hostTimeline: HostTimeline? = nil,
        onLevel: @escaping @Sendable (Float) -> Void = { _ in }
    ) throws -> TapHandler {
        let description = format.streamDescription.pointee
        return TapHandler(
            converter: try #require(AVAudioConverter(from: format, to: output)),
            writer: writer,
            outputFormat: output,
            srcFormat: format,
            currentFormat: { description },
            onFormatChange: {},
            onLevel: onLevel,
            pulse: pulse,
            timeline: timeline,
            hostTimeline: hostTimeline
        )
    }

    private static func host(_ seconds: Double) -> UInt64 { AudioConvertNanosToHostTime(UInt64(seconds * 1e9)) }

    /// Ten callbacks of a tone, stamped a hundredth of a second apart from `tenth` on.
    @available(macOS 14.2, *)
    private static func feed(_ handler: TapHandler, tenth: UInt64, in format: AVAudioFormat) throws {
        for step in 0..<10 {
            try send(handler, frames: AVAudioFrameCount(format.sampleRate / 100), at: tenth + host(Double(step) / 100), in: format)
        }
    }

    @available(macOS 14.2, *)
    private static func send(_ handler: TapHandler, frames: AVAudioFrameCount, at hostTime: UInt64, in format: AVAudioFormat) throws {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames * format.channelCount) { data[index] = 0.3 * sin(Float(index) * 0.05) }
        handler.process(bufferList: buffer.audioBufferList, at: hostTime)
    }

    /// Ten-millisecond callbacks of a tone, each arriving ten milliseconds after the last.
    @available(macOS 14.2, *)
    private static func feed(_ handler: TapHandler, seconds: Double, in format: AVAudioFormat, time: ManualTime) throws {
        let perCallback = AVAudioFrameCount(format.sampleRate / 100)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: perCallback))
        buffer.frameLength = perCallback
        let data = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(perCallback * format.channelCount) { data[index] = 0.3 * sin(Float(index) * 0.05) }
        for _ in 0..<Int(seconds * 100) {
            time.advance(.milliseconds(10))
            handler.process(bufferList: buffer.audioBufferList)
        }
    }
}

/// A clock a test moves by hand, for when a tap's buffers arrive.
private final class ManualTime: Sendable {
    private let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

    var now: ContinuousClock.Instant { instant.withLock { $0 } }

    func advance(_ duration: Duration) {
        instant.withLock { $0 += duration }
    }
}
#endif
