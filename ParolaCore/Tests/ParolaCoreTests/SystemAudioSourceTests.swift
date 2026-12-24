#if os(macOS)
import AVFoundation
import Foundation
import Testing
import os
@testable import ParolaCore

@Suite("System audio source")
struct SystemAudioSourceTests {
    private struct DisplayWentAway: Error {}

    @Test("a capture that ends by itself says so once, to a listener that asked before or after it ended")
    func captureThatEndsSaysSo() async {
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let early = SystemAudioSource()
        await early.whenCaptureEnds { heard.withLock { $0 += 1 } }
        await early.captureEnded(DisplayWentAway())
        await early.captureEnded(DisplayWentAway())
        let once = heard.withLock { $0 }
        #expect(once == 1)

        let late = SystemAudioSource()
        await late.captureEnded(DisplayWentAway())
        await late.whenCaptureEnds { heard.withLock { $0 += 1 } }
        let twice = heard.withLock { $0 }
        #expect(twice == 2)
    }

    @Test("a source named by its own type gives the file it records to, as it does behind the protocol")
    @available(macOS 14.2, *)
    func inFlightURLByTypeAndByProtocol() async {
        let system = SystemAudioSource()
        let systemDirect = await system.inFlightURL()
        let systemErased: any LiveAudioSource = system
        let systemViaProtocol = await systemErased.inFlightURL()
        #expect(systemDirect != nil)
        #expect(systemDirect == systemViaProtocol)

        let tap = ProcessTapAudioSource(processObjects: [])
        let tapDirect = await tap.inFlightURL()
        let tapErased: any LiveAudioSource = tap
        let tapViaProtocol = await tapErased.inFlightURL()
        #expect(tapDirect != nil)
        #expect(tapDirect == tapViaProtocol)
    }

    @Test("a capture asked to end says nothing when its stream stops after that")
    func stoppedCaptureSaysNothing() async {
        let heard = OSAllocatedUnfairLock(initialState: 0)
        let source = SystemAudioSource()
        await source.whenCaptureEnds { heard.withLock { $0 += 1 } }

        await source.cancel()
        await source.captureEnded(DisplayWentAway())

        let never = heard.withLock { $0 }
        #expect(never == 0)
    }

    @Test("system audio follows the main display, not whichever ScreenCaptureKit lists first")
    func mainDisplayIsChosen() {
        #expect(SystemAudioSource.captureDisplayID(among: [(id: 4, isMain: false), (id: 1, isMain: true)]) == 1)
        #expect(SystemAudioSource.captureDisplayID(among: [(id: 4, isMain: false)]) == 4)
        #expect(SystemAudioSource.captureDisplayID(among: []) == nil)
    }

    @Test("a stream that stops by itself is opened again into the same writer, and only one that won't open is told as the end")
    func stoppedStreamIsRebuiltOnce() async throws {
        let opener = StreamOpener(failsFrom: 3)
        let source = SystemAudioSource(samples: { _ in }, reopenWaits: [.zero], openStream: { try await opener.open($0) })
        let ended = OSAllocatedUnfairLock(initialState: 0)
        try await source.start()
        await source.whenCaptureEnds { ended.withLock { $0 += 1 } }

        await source.captureEnded(DisplayWentAway())
        #expect(opener.opened == 2)
        #expect(ended.withLock { $0 } == 0)
        #expect(opener.sharesOneWriter)

        await source.captureEnded(DisplayWentAway())
        #expect(opener.opened == 3)
        #expect(ended.withLock { $0 } == 1)
        await source.cancel()
    }

    @Test("a screen unplugged in a meeting: with no display to open on at first, the stream is tried again before the end is told")
    func reopensOnceADisplayIsThere() async throws {
        let opener = StreamOpener(failsFrom: 2, until: 4)
        let source = SystemAudioSource(samples: { _ in }, reopenWaits: [.zero, .zero, .milliseconds(1)], openStream: { try await opener.open($0) })
        let ended = OSAllocatedUnfairLock(initialState: 0)
        try await source.start()
        await source.whenCaptureEnds { ended.withLock { $0 += 1 } }

        await source.captureEnded(DisplayWentAway())

        #expect(opener.opened == 4)
        #expect(ended.withLock { $0 } == 0)
        #expect(opener.sharesOneWriter)
        await source.cancel()
    }

    @Test("a stop that lands while a stopped stream is coming back waits for it and stops the new stream")
    func stopDuringReopenStopsTheNewStream() async throws {
        let opener = StalledReopen()
        let source = SystemAudioSource(samples: { _ in }, openStream: { try await opener.open($0) })
        try await source.start()
        let ending = GuardedTask { await source.captureEnded(DisplayWentAway()) }
        await opener.gate.arrivals.wait(atLeast: 1, "the new stream to start coming up")

        let stopping = GuardedTask {
            await source.cancel()
            return opener.newStreamStops.value
        }
        await opener.reopenCancelled.wait("the stop to cancel the reopen")
        opener.gate.open()

        let stopsWhenStopReturned = try await stopping.value("the stop to finish")
        #expect(stopsWhenStopReturned == 1)
        _ = try await ending.value("the reopen to end")
    }

    @Test("a start made while the first is still opening its stream opens no second one")
    func overlappingStartsOpenOneStream() async throws {
        struct Starts: Sendable {
            var opens = 0
            var secondReturned = false
        }
        let starts = Awaitable(Starts())
        let gate = UninterruptibleGate()
        let source = SystemAudioSource(samples: { _ in }, openStream: { _ in
            starts.update { $0.opens += 1 }
            await gate.wait()
            return CountingStream(stops: Awaitable(0))
        })
        let first = GuardedTask { try await source.start() }
        await gate.arrivals.wait(atLeast: 1, "the first start to open its stream")
        let second = GuardedTask {
            try await source.start()
            starts.update { $0.secondReturned = true }
        }
        await starts.wait(until: { $0.opens >= 2 || $0.secondReturned }, "the second start to return or open a stream")
        gate.open()

        _ = try await first.value("the first start to finish")
        _ = try await second.value("the second start to finish")
        #expect(starts.value.opens == 1)
        await source.cancel()
    }

    @Test("a stop that lands while the stream is still opening closes the writer the start made")
    func stopDuringStartClosesTheWriter() async throws {
        let heard = Awaitable(0)
        let gate = UninterruptibleGate()
        let opened = OSAllocatedUnfairLock<SampleHandler?>(initialState: nil)
        let source = SystemAudioSource(samples: { samples in heard.update { $0 += samples.count } }, openStream: { handler in
            opened.withLock { $0 = handler }
            await gate.wait()
            return CountingStream(stops: Awaitable(0))
        })
        let starting = GuardedTask { try await source.start() }
        await gate.arrivals.wait(atLeast: 1, "the start to open its stream")

        await source.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { try await starting.value("the start to end") }

        let handler = try #require(opened.withLock { $0 })
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        handler.writer.write(buffer)
        #expect(heard.value == 0, "a buffer that reaches the writer after the start gave up must find it closed")
    }

    @Test("a stream that fails to open closes the writer the start made")
    func failedOpenClosesTheWriter() async throws {
        let heard = Awaitable(0)
        let opened = OSAllocatedUnfairLock<SampleHandler?>(initialState: nil)
        let source = SystemAudioSource(samples: { samples in heard.update { $0 += samples.count } }, openStream: { handler in
            opened.withLock { $0 = handler }
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        })
        await #expect(throws: ParolaError.self) { try await source.start() }

        let handler = try #require(opened.withLock { $0 })
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        handler.writer.write(buffer)
        #expect(heard.value == 0, "a buffer that reaches the writer after the open failed must find it closed")
    }
}

private struct CountingStream: SystemAudioStream {
    let stops: Awaitable<Int>
    func stop() async { stops.increment() }
}

/// The first open comes up at once; the reopen parks until the gate opens, deaf to cancellation as ScreenCaptureKit is.
private final class StalledReopen: Sendable {
    let gate = UninterruptibleGate()
    let reopenCancelled = TestSignal()
    let newStreamStops = Awaitable(0)
    private let opens = OSAllocatedUnfairLock(initialState: 0)

    func open(_ handler: SampleHandler) async throws -> any SystemAudioStream {
        let count = opens.withLock { opens in
            opens += 1
            return opens
        }
        guard count > 1 else { return CountingStream(stops: Awaitable(0)) }
        await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            reopenCancelled.fire()
        }
        return CountingStream(stops: newStreamStops)
    }
}

private final class StreamOpener: Sendable {
    private struct FakeStream: SystemAudioStream {
        func stop() async {}
    }

    private struct State {
        var opened = 0
        var writers: [ObjectIdentifier] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let failing: Range<Int>

    init(failsFrom first: Int, until end: Int = .max) { failing = first..<end }

    var opened: Int { state.withLock { $0.opened } }
    var sharesOneWriter: Bool { Set(state.withLock { $0.writers }).count == 1 }

    func open(_ handler: SampleHandler) async throws -> any SystemAudioStream {
        let count = state.withLock { state -> Int in
            state.opened += 1
            state.writers.append(ObjectIdentifier(handler.writer))
            return state.opened
        }
        if failing.contains(count) { throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart) }
        return FakeStream()
    }
}
#endif
