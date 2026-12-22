#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Whole-Mac tap")
struct WholeMacTapTests {
    @Test("a whole-Mac tap mixes every process but the excluded ones to a private stereo stream; an app tap takes in only its own")
    @available(macOS 14.2, *)
    func descriptionPerScope() {
        let whole = TapScope.allBut([5, 9]).makeDescription()
        #expect(whole.isExclusive)
        #expect(whole.processes == [5, 9])
        #expect(!whole.isMono)
        #expect(whole.isPrivate)
        #expect(whole.muteBehavior == .unmuted)

        let app = TapScope.processes([3]).makeDescription()
        #expect(!app.isExclusive)
        #expect(app.processes == [3])
        #expect(app.isPrivate)
    }

    @Test("Parola's own audio is left out: its own process and any process macOS holds it responsible for")
    @available(macOS 14.2, *)
    func ownProcessesAreExcluded() {
        let pids: [AudioObjectID: pid_t] = [1: 100, 2: 200, 3: 300, 4: 400]
        let responsible: [pid_t: pid_t] = [300: 100, 400: 400]
        let own = WholeMacTapDevice.ownProcesses(
            among: [1, 2, 3, 4, 5], ownPID: 100, pid: { pids[$0] }, responsiblePID: { responsible[$0] }
        )
        #expect(own == [1, 3])
    }
}

@Suite("Whole-Mac tap timeline")
struct HostTimelineTests {
    private static let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private static let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
    private let start = AudioGetCurrentHostTime() - hostTicks(60)

    @Test("a take that starts in silence lands its first sound at its own time, the quiet stretch written as silence")
    @available(macOS 14.2, *)
    func quietStart() throws {
        let timeline = HostTimeline()
        let (handler, written) = try Self.handler(timeline: timeline)
        timeline.begin(at: start)
        try Self.feed(handler, seconds: 1, from: start + Self.hostTicks(2))
        #expect(abs(written() - 48_000) < 800, "two quiet seconds and one of sound, got \(written()) frames")
    }

    @Test("a stretch with no buffers mid-take is written as silence by the host clock, and jitter under the threshold is left alone")
    @available(macOS 14.2, *)
    func gapMidTake() throws {
        let timeline = HostTimeline()
        let (handler, written) = try Self.handler(timeline: timeline)
        timeline.begin(at: start)
        try Self.feed(handler, seconds: 1, from: start, jitter: Self.hostTicks(0.005))
        try Self.feed(handler, seconds: 1, from: start + Self.hostTicks(4))
        #expect(abs(written() - 72_000) < 1_600, "1 s of sound spread over 1.5 s by 5 ms gaps left alone, 2.5 s with no buffers, 1 s; got \(written()) frames")
    }

    @Test("silence written while a quiet stretch lasts is not written again when sound comes back, and the rest of the stretch is")
    @available(macOS 14.2, *)
    func quietWrittenOnce() throws {
        let timeline = HostTimeline()
        let (handler, written) = try Self.handler(timeline: timeline)
        timeline.begin(at: start)
        try Self.feed(handler, seconds: 1, from: start)
        for tenth in 1...19 { handler.writeQuiet(upTo: start + Self.hostTicks(1 + Double(tenth) / 10)) }
        #expect(abs(written() - 46_400) < 800, "a second of sound and 1.9 quiet ones, got \(written()) frames")
        try Self.feed(handler, seconds: 1, from: start + Self.hostTicks(2.95))
        #expect(abs(written() - 63_200) < 800, "the last 50 ms of the stretch count too, got \(written()) frames")
    }

    @Test("five quiet minutes written a tick at a time are five minutes in the file, whatever part of a frame each tick ends on")
    @available(macOS 14.2, *)
    func quietKeepsExactTime() throws {
        let timeline = HostTimeline()
        let (handler, written) = try Self.handler(timeline: timeline)
        timeline.begin(at: start)
        for tick in 1...3_000 { handler.writeQuiet(upTo: start + Self.hostTicks(Double(tick) * 0.10003)) }
        #expect(abs(written() - 4_801_440) <= 2, "300.09 s at 16 kHz, got \(written()) frames")
    }

    @Test("a paused stretch stays out of the file; the quiet time before the pause and after the resume goes in")
    @available(macOS 14.2, *)
    func pauseStaysOut() throws {
        let timeline = HostTimeline()
        let (handler, written) = try Self.handler(timeline: timeline)
        timeline.begin(at: start)
        try Self.feed(handler, seconds: 1, from: start)
        handler.setPaused(true)
        timeline.setPaused(true, at: start + Self.hostTicks(3))
        try Self.feed(handler, seconds: 1, from: start + Self.hostTicks(4))
        timeline.setPaused(false, at: start + Self.hostTicks(10))
        handler.setPaused(false)
        try Self.feed(handler, seconds: 1, from: start + Self.hostTicks(11))
        #expect(abs(written() - 80_000) < 1_600, "1 s, two quiet ones, one more after the resume, 1 s; got \(written()) frames")
    }

    @Test("the quiet tail up to Stop is owed to the file, once, and a Stop in a pause owes only what came before it")
    func quietTail() throws {
        let timeline = HostTimeline()
        timeline.begin(at: start)
        _ = timeline.gap(from: start, to: start + Self.hostTicks(1))
        let owed = try #require(timeline.close(at: start + Self.hostTicks(4)))
        #expect(abs(owed.wallSeconds - 3) < 0.05, "\(owed)")
        #expect(timeline.close(at: start + Self.hostTicks(9)) == nil)

        let paused = HostTimeline()
        paused.begin(at: start)
        paused.setPaused(true, at: start + Self.hostTicks(2))
        let beforePause = try #require(paused.close(at: start + Self.hostTicks(30)))
        #expect(abs(beforePause.wallSeconds - 2) < 0.05, "\(beforePause)")
    }

    @available(macOS 14.2, *)
    private static func handler(timeline: HostTimeline?) throws -> (TapHandler, @Sendable () -> Int) {
        let written = OSAllocatedUnfairLock(initialState: 0)
        let description = source.streamDescription.pointee
        let handler = TapHandler(
            converter: try #require(CaptureConverter.make(from: source, to: output)),
            writer: CaptureFileWriter { buffer in
                let frames = Int(buffer.frameLength)
                written.withLock { $0 += frames }
            },
            outputFormat: output,
            srcFormat: source,
            currentFormat: { description },
            onFormatChange: {},
            onLevel: { _ in },
            hostTimeline: timeline
        )
        return (handler, { written.withLock { $0 } })
    }

    private static func hostTicks(_ seconds: Double) -> UInt64 {
        AudioConvertNanosToHostTime(UInt64(seconds * 1e9))
    }

    /// Ten-millisecond buffers of a tone stamped on the host clock from `start`, each `jitter` later than the last ended.
    @available(macOS 14.2, *)
    private static func feed(_ handler: TapHandler, seconds: Double, from start: UInt64, jitter: UInt64 = 0) throws {
        let perCallback = AVAudioFrameCount(source.sampleRate / 100)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: perCallback))
        buffer.frameLength = perCallback
        let data = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(perCallback * source.channelCount) { data[index] = 0.3 * sin(Float(index) * 0.05) }
        let step = hostTicks(0.01)
        for callback in 0..<UInt64(seconds * 100) {
            handler.process(bufferList: buffer.audioBufferList, at: start + callback * (step + jitter))
        }
    }
}

@Suite("Whole-Mac tap reconnect")
struct WholeMacTapReconnectTests {
    @Test("a format change while the device is still starting waits for that start, then builds one new tap and lets the old one go", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func changeWaitsForTheStart() async throws {
        let fake = FakeTapDevice(parkedStarts: [1])
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await clock.startParked(tap)
        fake.moveFormat(to: 44_100, tellings: 2)
        await clock.run(for: .seconds(1))
        #expect(fake.scopes.count == 1, "no rebuild while the device is still starting")

        fake.setOwnProcesses([9, 12])
        fake.openStart(1)
        await clock.run(until: "a new tap to be built and the old one let go") { fake.starts == 2 && fake.released == [201] }
        await clock.run(for: .seconds(20))
        #expect(fake.scopes == [.allBut([9]), .allBut([9, 12])], "one new tap, leaving out Parola's processes as they are by then")
        await tap.cancel()
        #expect(fake.released == [201, 202])
    }

    @Test("a start that never comes back is given up after its limit, and the new format still gets its tap", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func stuckStartIsGivenUp() async throws {
        let fake = FakeTapDevice(parkedStarts: [1])
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await clock.startParked(tap)
        fake.moveFormat(to: 44_100)
        await clock.run(until: "a new tap to be started") { fake.starts == 2 }
        await tap.cancel()
        fake.openStart(1)
    }

    @Test("a quiet Mac is left alone however long it lasts, and one that plays with no buffer coming gets a new tap", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func quietIsNotAStall() async throws {
        let fake = FakeTapDevice()
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await tap.start()
        await clock.run(for: .seconds(60))
        #expect(fake.scopes.count == 1)

        fake.setPlaying(true)
        await clock.run(until: "a new tap to be built") { fake.scopes.count == 2 }
        await tap.cancel()
    }

    @Test("a tap that brings nothing of what plays, no buffers or only zeros, says so until sound comes; a quiet Mac never does", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func missedSoundIsTold() async throws {
        let fake = FakeTapDevice()
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await tap.start()
        for _ in 0..<60 {
            await clock.run(for: .seconds(1))
            #expect(!tap.levelMeter.missesSound)
        }

        fake.setPlaying(true)
        await clock.run(until: "the stall to be told") { tap.levelMeter.missesSound }
        fake.feed(tap: fake.scopes.count, amplitude: 0.3)
        await clock.run(until: "the sound to end that") { !tap.levelMeter.missesSound }
        for second in 1...70 {
            fake.feed(tap: fake.scopes.count, amplitude: 0)
            await clock.run(for: .seconds(1))
            if second == 30 { #expect(!tap.levelMeter.missesSound, "a pause in a call") }
        }
        #expect(tap.levelMeter.missesSound)
        await tap.cancel()
    }

    @Test("a tap that can't be built or started again ends the capture and tells the take once", .timeLimit(.minutes(1)), arguments: [true, false])
    @available(macOS 14.2, *)
    func failedReconnectsEndTheCapture(installFails: Bool) async throws {
        let fake = FakeTapDevice(installFailsFrom: installFails ? 2 : nil, startFailsFrom: installFails ? nil : 2)
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        let ended = Awaitable(0)
        await tap.whenCaptureEnds { ended.increment() }
        try await tap.start()
        fake.setPlaying(true)
        fake.moveFormat(to: 44_100)
        await clock.run(until: "the take to be told") { ended.value == 1 }
        let built = fake.scopes.count
        await clock.run(for: .seconds(60))
        #expect(ended.value == 1)
        #expect(fake.scopes.count == built, "nothing reconnects after the end")
        #expect(fake.released.count == fake.starts, "every tap that was started is let go at the end, before Stop")
        await tap.cancel()
    }

    @Test("Stop finishes at its limit even when Core Audio won't let the tap go", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func stopIsBounded() async throws {
        let fake = FakeTapDevice(releaseBlocks: true)
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await tap.start()
        let stopped = TestSignal()
        let stopping = Task {
            await tap.cancel()
            stopped.fire()
        }
        await clock.run(until: "the stop to give up waiting") { stopped.value }
        await stopping.value
        fake.openRelease()
    }

    @Test("a tap that won't stop when it is replaced brings nothing more to the file, and the new one does", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func replacedTapWritesNothing() async throws {
        let fake = FakeTapDevice(stopBlocks: true)
        let clock = TestClock()
        let sound = OSAllocatedUnfairLock(initialState: 0)
        let tap = fake.source(clock: clock) { samples in
            let loud = samples.count { $0 != 0 }
            sound.withLock { $0 += loud }
        }
        try await tap.start()
        fake.moveFormat(to: 44_100)
        await clock.run(until: "the new tap to be started") { fake.starts == 2 }

        fake.feed(tap: 1, amplitude: 0.3)
        #expect(sound.withLock { $0 } == 0)
        fake.feed(tap: 2, amplitude: 0.3)
        #expect(sound.withLock { $0 } > 0)
        fake.openStop()
        await tap.cancel()
    }

    @Test("a tap built while Stop comes is let go and never started", .timeLimit(.minutes(1)))
    @available(macOS 14.2, *)
    func stopDuringARebuild() async throws {
        let fake = FakeTapDevice(parkedInstalls: [2])
        let clock = TestClock()
        let tap = fake.source(clock: clock)
        try await tap.start()
        await pollUntil("the first start") { fake.starts == 1 }
        fake.moveFormat(to: 44_100)
        await clock.run(until: "the rebuild to be under way") { fake.scopes.count == 2 }
        await tap.cancel()
        fake.openInstall(2)
        await clock.run(until: "the new tap to be let go") { fake.released.contains(202) }
        #expect(fake.starts == 1)
    }
}

private extension TestClock {
    /// Starts a tap whose device start is parked, moving on past the wait for it.
    @available(macOS 14.2, *)
    func startParked(_ tap: WholeMacTapSource) async throws {
        let returned = TestSignal()
        let starting = Task {
            defer { returned.fire() }
            try await tap.start()
        }
        await run(until: "the tap's start to return") { returned.value }
        try await starting.value
    }

    /// Moves on in small steps, giving what wakes a moment to go back to sleep.
    func run(for duration: Swift.Duration) async {
        var left = duration
        while left > .zero {
            advance(by: .milliseconds(100))
            left -= .milliseconds(100)
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func run(until description: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool) async {
        await pollUntil(description, timeout: .seconds(30), sourceLocation: sourceLocation) {
            advance(by: .milliseconds(100))
            return await condition()
        }
    }
}

/// Stands in for Core Audio under a whole-Mac tap: records what the tap asks for, parks the calls it is told to, and moves the tap's format on request.
@available(macOS 14.2, *)
final class FakeTapDevice: Sendable {
    private struct State {
        var scopes: [TapScope] = []
        var starts = 0
        var released: [AudioObjectID] = []
        var rate = 48_000.0
        var playing = false
        var ownProcesses: [AudioObjectID] = [9]
        var onFormatChange: (@Sendable () -> Void)?
        var taps: [Int: (handler: TapHandler, queue: DispatchQueue)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let startGates: [Int: BlockingGate]
    private let installGates: [Int: BlockingGate]
    private let stopGate: BlockingGate?
    private let releaseGate: BlockingGate?
    private let installFailsFrom: Int?
    private let startFailsFrom: Int?

    init(
        parkedStarts: [Int] = [], parkedInstalls: [Int] = [], installFailsFrom: Int? = nil, startFailsFrom: Int? = nil,
        stopBlocks: Bool = false, releaseBlocks: Bool = false
    ) {
        startGates = Dictionary(uniqueKeysWithValues: parkedStarts.map { ($0, BlockingGate()) })
        installGates = Dictionary(uniqueKeysWithValues: parkedInstalls.map { ($0, BlockingGate()) })
        stopGate = stopBlocks ? BlockingGate() : nil
        releaseGate = releaseBlocks ? BlockingGate() : nil
        self.installFailsFrom = installFailsFrom
        self.startFailsFrom = startFailsFrom
    }

    /// What each tap built so far was to take in.
    var scopes: [TapScope] { state.withLock { $0.scopes } }
    var starts: Int { state.withLock { $0.starts } }
    var released: [AudioObjectID] { state.withLock { $0.released } }

    func openStart(_ number: Int) { startGates[number]?.open() }
    func openInstall(_ number: Int) { installGates[number]?.open() }
    func openStop() { stopGate?.open() }
    func openRelease() { releaseGate?.open() }
    func setPlaying(_ playing: Bool) { state.withLock { $0.playing = playing } }
    func setOwnProcesses(_ objects: [AudioObjectID]) { state.withLock { $0.ownProcesses = objects } }

    func moveFormat(to rate: Double, tellings: Int = 1) {
        let tell = state.withLock { state in
            state.rate = rate
            return state.onFormatChange
        }
        for _ in 0..<tellings { tell?() }
    }

    /// A tenth of a second from tap `number`, as its IO block hands it over.
    func feed(tap number: Int, amplitude: Float) {
        guard let (handler, queue) = state.withLockUnchecked({ $0.taps[number] }) else { return }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        buffer.frameLength = 4_800
        for index in 0..<9_600 { buffer.floatChannelData![0][index] = amplitude * sin(Float(index) * 0.05) }
        queue.sync { handler.process(bufferList: buffer.audioBufferList) }
    }

    func source(clock: any Clock<Duration>, samples sink: @escaping @Sendable ([Float]) -> Void = { _ in }) -> WholeMacTapSource {
        WholeMacTapSource(samples: sink, device: device, watch: TrackReconnect.Watch(clock: clock))
    }

    var device: WholeMacTapDevice {
        WholeMacTapDevice(
            install: { [self] scope, setup in try install(scope, setup) },
            start: { [self] _ in start() },
            stop: { [self] _ in stopGate?.wait() },
            release: { [self] parts in
                state.withLock { $0.released.append(parts.aggregateID) }
                releaseGate?.wait()
            },
            signature: { [self] _ in TrackSignature(device: 7, sampleRate: state.withLock { $0.rate }, channels: 2) },
            ownProcesses: { [self] in state.withLock { $0.ownProcesses } },
            isAnythingPlaying: { [self] in state.withLock { $0.playing } },
            listen: { _ in [] }
        )
    }

    private func install(_ scope: TapScope, _ setup: TapSetup) throws -> ProcessTapAudioSource.TapParts {
        let (number, rate) = state.withLock { state -> (Int, Double) in
            state.scopes.append(scope)
            state.onFormatChange = setup.onFormatChange
            return (state.scopes.count, state.rate)
        }
        installGates[number]?.wait()
        if let installFailsFrom, number >= installFailsFrom { throw ParolaError.captureUnavailable(scope.failureText) }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)!
        let description = format.streamDescription.pointee
        let handler = TapHandler(
            converter: CaptureConverter.make(from: format, to: setup.outputFormat)!,
            writer: try setup.makeWriter(),
            outputFormat: setup.outputFormat,
            srcFormat: format,
            currentFormat: { description },
            onFormatChange: setup.onFormatChange,
            onLevel: { _ in },
            pulse: setup.pulse,
            hostTimeline: setup.timeline
        )
        state.withLockUnchecked { $0.taps[number] = (handler, setup.queue) }
        let ioProc: AudioDeviceIOProcID = { _, _, _, _, _, _, _ in noErr }
        return ProcessTapAudioSource.TapParts(
            tapID: AudioObjectID(100 + number), description: scope.makeDescription(), aggregateID: AudioObjectID(200 + number),
            ioProcID: ioProc, formatListener: nil, handler: handler
        )
    }

    private func start() -> Bool {
        let number = state.withLock { state -> Int in
            state.starts += 1
            return state.starts
        }
        startGates[number]?.wait()
        return startFailsFrom.map { number < $0 } ?? true
    }
}
#endif
