#if os(macOS)
import AVFoundation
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
        on format: AVAudioFormat, writer: CaptureFileWriter, pulse: TapPulse, timeline: TapTimeline
    ) throws -> TapHandler {
        let description = format.streamDescription.pointee
        return TapHandler(
            converter: try #require(AVAudioConverter(from: format, to: output)),
            writer: writer,
            outputFormat: output,
            srcFormat: format,
            currentFormat: { description },
            onFormatChange: {},
            onLevel: { _ in },
            pulse: pulse,
            timeline: timeline
        )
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
