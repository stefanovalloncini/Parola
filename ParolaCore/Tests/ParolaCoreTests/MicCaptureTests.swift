import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

// @unchecked Sendable: every field is behind `lock`; the capture's actor installs the tap and the test feeds it from another thread.
final class FakeMicEngine: MicInputEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var block: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private var running = false
    private var taps = 0
    private var installed: AVAudioFormat?
    private var removedWhileRunning = false
    let hardwareFormat: AVAudioFormat
    let failsToStart: Bool
    /// When set, a start blocks on it, as a HAL call into a wedged coreaudiod does.
    let hangsOn: DispatchSemaphore?
    /// A start that returns with the engine already stopped, as one an HFP switch stops at once.
    let diesOnStart: Bool
    /// When set, a stop blocks on it.
    let stopHangsOn: DispatchSemaphore?
    let changeObject: AnyObject = NSObject()
    /// The host time a buffer of this length that arrives now was captured from.
    private let stamp: @Sendable (Duration) -> UInt64

    init(
        format: AVAudioFormat, failsToStart: Bool = false, hangsOn: DispatchSemaphore? = nil, diesOnStart: Bool = false,
        stopHangsOn: DispatchSemaphore? = nil, stamp: @escaping @Sendable (Duration) -> UInt64 = { _ in mach_absolute_time() }
    ) {
        self.stamp = stamp
        self.hardwareFormat = format
        self.failsToStart = failsToStart
        self.hangsOn = hangsOn
        self.diesOnStart = diesOnStart
        self.stopHangsOn = stopHangsOn
    }

    var isRunning: Bool { lock.withLock { running } }
    var tapCount: Int { lock.withLock { taps } }
    private var inputSignature: MicInputSignature?
    var signature: MicInputSignature {
        lock.withLock { inputSignature }
            ?? MicInputSignature(deviceID: 41, sampleRate: hardwareFormat.sampleRate, channels: hardwareFormat.channelCount)
    }

    /// The input moves to another device or hardware format, as an aggregate being torn down or a rate change does.
    func move(to signature: MicInputSignature) {
        lock.withLock { inputSignature = signature }
    }

    /// Stops by itself, as an engine does when its hardware changes under it.
    func stopByItself() {
        lock.withLock { running = false }
    }
    var hasTap: Bool { lock.withLock { block != nil } }

    func installTap(bufferSize: AVAudioFrameCount, format: AVAudioFormat, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        lock.withLock {
            self.block = block
            installed = format
            taps += 1
        }
    }

    /// The format the capture tapped with.
    var tapFormat: AVAudioFormat? { lock.withLock { installed } }

    func removeTap() {
        lock.withLock {
            if running { removedWhileRunning = true }
            block = nil
        }
    }

    /// Whether a tap came off while the engine still ran its input.
    var tapCameOffWhileRunning: Bool { lock.withLock { removedWhileRunning } }

    func start() throws {
        hangsOn?.wait()
        if failsToStart { throw NSError(domain: NSOSStatusErrorDomain, code: -10868) }
        lock.withLock { running = !diesOnStart }
    }

    func stop() {
        stopHangsOn?.wait()
        lock.withLock { running = false }
    }

    /// Feeds one buffer through the tap, as the hardware would; false once no tap is installed.
    @discardableResult
    func deliver(_ buffer: AVAudioPCMBuffer, hostTime: UInt64? = nil, untimed: Bool = false) -> Bool {
        guard let block = lock.withLock({ block }) else { return false }
        // A tap asked for anything but the hardware's own rate and channel count gets nothing, as a real input node gives it.
        guard let tapped = tapFormat, tapped.sampleRate == hardwareFormat.sampleRate,
              tapped.channelCount == hardwareFormat.channelCount else { return false }
        let captured = hostTime ?? stamp(.seconds(Double(buffer.frameLength) / buffer.format.sampleRate))
        block(buffer, untimed ? AVAudioTime(sampleTime: 0, atRate: hardwareFormat.sampleRate) : AVAudioTime(hostTime: captured))
        return true
    }

    /// A tenth of a second at the tap's format, with a tone on `channel` and silence on the others.
    func tone(on channel: Int = 0, amplitude: Float = 0.5) -> AVAudioPCMBuffer {
        let format = tapFormat ?? hardwareFormat
        let frames = AVAudioFrameCount(format.sampleRate / 10)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for ch in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frames) {
                buffer.floatChannelData![ch][frame] = ch == channel ? sinf(Float(frame) * 0.05) * amplitude : 0
            }
        }
        return buffer
    }
}

/// Hands out a fake engine per open, as each start and restart builds a fresh one; the next opens take `formats` in order, the last one repeating.
// @unchecked Sendable: every field is behind `lock`.
final class FakeMicHardware: @unchecked Sendable {
    private let lock = NSLock()
    private var formats: [AVAudioFormat]
    private var opened: [FakeMicEngine] = []
    private var input = true
    private var names: [String]
    private var failingStarts = 0
    private var hangingStarts = 0
    private var hang: DispatchSemaphore?
    private var dyingStarts = 0
    private var stopHang: DispatchSemaphore?

    init(formats: [AVAudioFormat], names: [String] = ["MacBook Pro Microphone"]) {
        self.formats = formats
        self.names = names
    }

    var engines: [FakeMicEngine] { lock.withLock { opened } }
    var latest: FakeMicEngine? { engines.last }

    func setHasInput(_ value: Bool) { lock.withLock { input = value } }
    func setFormats(_ value: [AVAudioFormat]) { lock.withLock { formats = value } }
    func failNextStarts(_ count: Int) { lock.withLock { failingStarts = count } }
    func dieNextStarts(_ count: Int) { lock.withLock { dyingStarts = count } }
    func hangStops(on gate: DispatchSemaphore) { lock.withLock { stopHang = gate } }
    func hangNextStarts(_ count: Int, on gate: DispatchSemaphore) {
        lock.withLock {
            hangingStarts = count
            hang = gate
        }
    }

    private var linkAnswer: (link: MicLink, gate: DispatchSemaphore?) = (MicLink(), nil)

    /// What each input's device says of itself, once `gate` opens when there is one.
    func setLink(_ link: MicLink, after gate: DispatchSemaphore? = nil) { lock.withLock { linkAnswer = (link, gate) } }

    private var arrivalOffset = Duration.zero
    private var manualNow: ContinuousClock.Instant?
    private var devices: [String: (format: AVAudioFormat, name: String, fails: Bool)] = [:]
    private var opens: [String?] = []

    /// Buffers from now on arrive `duration` later than the real clock says, as after a gap nothing was heard in.
    func skipAhead(_ duration: Duration) { lock.withLock { arrivalOffset += duration } }

    /// Arrival times stand still from now on and move only by `advance`, so a test lays out the take's timeline itself. The
    /// host times buffers carry move with them, less the Mac's sleep.
    func useManualTime() {
        lock.withLock {
            let now = ContinuousClock.now
            manualNow = now
            manualStart = (now, mach_absolute_time())
        }
    }

    private var manualStart: (at: ContinuousClock.Instant, host: UInt64)?

    /// The host time `length` before now.
    func hostTime(before length: Duration) -> UInt64 {
        lock.withLock {
            var start = mach_absolute_time(), awake = arrivalOffset - length
            if let manualStart, let manualNow {
                start = manualStart.host
                awake = manualStart.at.duration(to: manualNow) - slept - length
            }
            let ticks = AVAudioTime.hostTime(forSeconds: abs(awake / .seconds(1)))
            return awake < .zero ? start - ticks : start + ticks
        }
    }

    func advance(_ duration: Duration) { lock.withLock { manualNow = (manualNow ?? .now) + duration } }

    private var slept = Duration.zero

    /// The Mac sleeps for `duration`: the clock runs on, the take can't.
    func sleep(_ duration: Duration) {
        advance(duration)
        lock.withLock { slept += duration }
    }

    /// Another input the Mac lists under `uid`; one that `fails` refuses every start.
    func addDevice(_ uid: String, format: AVAudioFormat, name: String, fails: Bool = false) {
        lock.withLock { devices[uid] = (format, name, fails) }
    }

    func removeDevice(_ uid: String) { lock.withLock { devices[uid] = nil } }

    /// The input each open asked for, nil for the default.
    var openedUIDs: [String?] { lock.withLock { opens } }

    var hardware: MicHardware {
        MicHardware(
            openInput: { [self] uid, exact in try open(uid, exact: exact) },
            hasInput: { [self] _ in lock.withLock { input } },
            inputName: { [self] uid in lock.withLock { uid.flatMap { devices[$0]?.name } ?? names.first } },
            hostNow: { [self] in hostTime(before: .zero) },
            link: { [self] _, _ in
                let answer = lock.withLock { linkAnswer }
                answer.gate?.wait()
                return answer.link
            }
        )
    }

    /// A listed input opens as itself; one that isn't listed fails when the capture asks for it exactly, else falls to the default.
    private func open(_ uid: String?, exact: Bool) throws -> FakeMicEngine {
        let device = lock.withLock { () -> (format: AVAudioFormat, name: String, fails: Bool)? in
            opens.append(uid)
            guard let uid else { return nil }
            return devices[uid]
        }
        guard let device else {
            if exact, uid != nil { throw MicrophoneUnavailable(.noInput) }
            return open()
        }
        return lock.withLock {
            let engine = FakeMicEngine(
                format: device.format, failsToStart: device.fails, stopHangsOn: stopHang, stamp: { [self] in hostTime(before: $0) }
            )
            opened.append(engine)
            return engine
        }
    }

    private func open() -> FakeMicEngine {
        lock.withLock {
            let format = formats.count > 1 ? formats.removeFirst() : formats[0]
            if names.count > 1, !opened.isEmpty { names.removeFirst() }
            let fails = failingStarts > 0
            if fails { failingStarts -= 1 }
            let hangs = hangingStarts > 0
            if hangs { hangingStarts -= 1 }
            let dies = dyingStarts > 0
            if dies { dyingStarts -= 1 }
            let engine = FakeMicEngine(
                format: format, failsToStart: fails, hangsOn: hangs ? hang : nil, diesOnStart: dies, stopHangsOn: stopHang,
                stamp: { [self] in hostTime(before: $0) }
            )
            opened.append(engine)
            return engine
        }
    }
}

/// What a sample capture handed its sink.
final class SinkRecord: Sendable {
    let samples = Awaitable<[Float]>([])

    var sink: @Sendable ([Float]) -> Void {
        { [samples] chunk in samples.update { $0.append(contentsOf: chunk) } }
    }

    var peak: Float { samples.value.map(abs).max() ?? 0 }
}

extension AVAudioFormat {
    static let builtInMic = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    static func discrete(_ channels: UInt32, rate: Double = 48_000) -> AVAudioFormat {
        AVAudioFormat(
            standardFormatWithSampleRate: rate,
            channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!
        )
    }
}

extension MicAudioSource {
    static func sampling(into sink: @escaping @Sendable ([Float]) -> Void, on hardware: FakeMicHardware) -> MicAudioSource {
        MicAudioSource(deviceUID: nil, filePrefix: "", fileURL: nil, sink: sink, captureMute: nil, hardware: hardware.hardware, watch: nil)
    }
}

@Suite("Microphone capture")
struct MicCaptureTests {
    @Test("an engine stops before its tap comes off, at a restart and at Stop", .timeLimit(.minutes(1)))
    func engineStopsBeforeItsTapComesOff() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart") { hardware.engines.count == 2 }
        _ = try await mic.prepare()

        #expect(hardware.engines.allSatisfy { !$0.isRunning && !$0.hasTap })
        #expect(hardware.engines.allSatisfy { !$0.tapCameOffWhileRunning })
    }

    @Test("an input macOS hands over at 0 Hz fails with its own sentence and is never tapped")
    func unusableInputsFailBeforeTheTap() async throws {
        let hardware = FakeMicHardware(formats: [AVAudioFormat()])
        let mic = MicAudioSource.sampling(into: { _ in }, on: hardware)

        await #expect(throws: MicrophoneUnavailable(.noSignal)) { try await mic.start() }
        hardware.setHasInput(false)
        await #expect(throws: MicrophoneUnavailable(.noInput)) { try await mic.start() }
        #expect(hardware.engines.allSatisfy { $0.tapCount == 0 }, "a tap on a 0 Hz format raises an exception nothing catches")

        #expect(MicInputCheck.problem(of: .discrete(4), hasInput: { true }) == nil, "a wide input is mixed down, not refused")
        let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)!
        #expect(MicInputCheck.problem(of: int16, hasInput: { true }) == nil, "the hardware's own sample format never matters")
        let tapped = try #require(MicInputCheck.tapFormat(for: int16))
        #expect(tapped.commonFormat == .pcmFormatFloat32 && !tapped.isInterleaved && tapped.sampleRate == 48_000)
    }

    @Test("an engine that won't start fails with the fixed sentence, not its OSStatus")
    func engineStartFailureIsWorded() async throws {
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.failNextStarts(1)
        let mic = MicAudioSource.sampling(into: { _ in }, on: hardware)

        await #expect(throws: MicrophoneUnavailable(.didNotStart)) { try await mic.start() }
        #expect(hardware.latest?.tapCount == 1)
        try await mic.start()
        #expect(hardware.latest?.isRunning == true, "a failed start leaves nothing behind that blocks the next")
        await mic.cancel()
    }

    @Test("a four-input interface keeps the mic on its third input")
    func wideInputIsMixedDown() async throws {
        let hardware = FakeMicHardware(formats: [.discrete(4)])
        let record = SinkRecord()
        let mic = MicAudioSource.sampling(into: record.sink, on: hardware)
        try await mic.start()
        let engine = try #require(hardware.latest)

        for _ in 0..<5 { engine.deliver(engine.tone(on: 2)) }
        await record.samples.wait(until: { $0.count >= 6_400 }, "the converted samples")
        await mic.cancel()

        #expect(record.peak > 0.2)
    }

    @Test("a held mute hands the file and the sink silence of the same length, and what comes after it is heard", .timeLimit(.minutes(1)))
    func heldMuteWritesSilenceOfTheSameLength() async throws {
        let mute = CaptureMute()
        let heard = SinkRecord(), muted = SinkRecord()
        let open = FakeMicHardware(formats: [.builtInMic]), quiet = FakeMicHardware(formats: [.builtInMic])
        let control = MicAudioSource.sampling(into: heard.sink, on: open)
        let sampling = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: nil, sink: muted.sink, captureMute: mute, hardware: quiet.hardware, watch: nil
        )
        let file = scratchWAV(), controlFile = scratchWAV()
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: controlFile)
        }
        let fileOpen = FakeMicHardware(formats: [.builtInMic]), fileQuiet = FakeMicHardware(formats: [.builtInMic])
        let controlWriter = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: controlFile, sink: nil, captureMute: nil, hardware: fileOpen.hardware, watch: nil
        )
        let writer = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: mute, hardware: fileQuiet.hardware, watch: nil
        )
        for hardware in [open, quiet, fileOpen, fileQuiet] {
            hardware.useManualTime()
            hardware.advance(.seconds(-60))
        }
        for capture in [control, sampling, controlWriter, writer] { try await capture.start() }
        let engines = try [open, quiet, fileOpen, fileQuiet].map { try #require($0.latest) }

        // The buffers follow each other in time, as an input's do: five stamped with the same moment before the engine opened aren't believed.
        func deliverTenth() {
            for hardware in [open, quiet, fileOpen, fileQuiet] { hardware.advance(.milliseconds(100)) }
            for engine in engines { engine.deliver(engine.tone()) }
        }
        func now() -> ContinuousClock.Instant { MicAudioSource.instant(ofHostTime: quiet.hostTime(before: .zero)) }
        mute.hold(from: now() - .milliseconds(10))
        for _ in 0..<5 { deliverTenth() }
        mute.release(at: now() + .milliseconds(10))
        await muted.samples.wait(until: { $0.count >= 6_400 }, "the muted samples")
        await heard.samples.wait(until: { $0.count >= 6_400 }, "the open samples")
        let mutedCount = muted.samples.value.count
        #expect(muted.peak == 0, "nothing said while muted reaches the live text")
        #expect(heard.peak > 0.2)

        for _ in 0..<5 { deliverTenth() }
        await muted.samples.wait(until: { $0.count >= mutedCount + 6_400 }, "the samples after the mute")
        await heard.samples.wait(until: { $0.count >= mutedCount + 6_400 }, "the open samples after")
        await control.cancel()
        await sampling.cancel()
        _ = try await controlWriter.prepare()
        _ = try await writer.prepare()

        #expect(muted.samples.value.count == heard.samples.value.count, "the muted stretch keeps its length")
        let after = muted.samples.value.dropFirst(mutedCount + 400)
        #expect((after.map(abs).max() ?? 0) > 0.2, "audio after the mute comes through")
        let written = try samples(in: file), open16 = try samples(in: controlFile)
        #expect(written.count == open16.count, "the file is as long as one recorded without a mute")
        let mutedStretch = written.prefix(mutedCount)
        #expect((mutedStretch.map(abs).max() ?? 1) == 0, "the muted stretch is silence in the file")
        #expect((written.dropFirst(mutedCount + 400).map(abs).max() ?? 0) > 0.2)
    }

    @Test("a device that never says how late it is costs the log its line, and the take nothing", .timeLimit(.minutes(1)), arguments: [true, false])
    func silentDeviceCostsNoSound(answers: Bool) async throws {
        let sink = CapturingDiagnosticsSink()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.useManualTime()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        hardware.setLink(MicLink(kind: .bluetooth, statedDelay: 35), after: answers ? nil : gate)
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }

        try await ParolaLog.withSink(sink) {
            let mic = MicAudioSource(
                deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: nil, hardware: hardware.hardware, watch: nil
            )
            try await mic.start()
            let input = try #require(hardware.latest)
            if answers { await pollUntil("the device to answer") { await mic.knowsItsLink() } }
            hardware.advance(.milliseconds(200))
            for _ in 0..<30 {
                hardware.advance(.milliseconds(100))
                input.deliver(input.tone(), hostTime: hardware.hostTime(before: .milliseconds(220)))
            }
            _ = try await mic.prepare()
        }

        let written = Int(try frames(in: file))
        #expect(abs(written - 48_000) <= 16, "three seconds: \(written) frames")
        let lines = sink.records.filter { $0.message.rendered == "the microphone hands its sound over this many milliseconds late" }
        #expect(lines.map(\.formattedFields) == (answers ? ["mode=bluetooth offset=120 stated=35"] : []))
    }

    @Test("a buffer with no capture time is muted by when it arrived, however late it is written", .timeLimit(.minutes(1)))
    func untimedBufferIsMutedByItsArrival() async throws {
        let mute = CaptureMute()
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let writer = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: mute, hardware: hardware.hardware, watch: nil
        )
        try await writer.start()
        let engine = try #require(hardware.latest)

        let started = ContinuousClock.now
        hardware.skipAhead(.seconds(-5))
        mute.hold(from: started - .seconds(10))
        for _ in 0..<5 { engine.deliver(engine.tone(), untimed: true) }
        mute.release(at: started - .seconds(1))
        _ = try await writer.prepare()

        let written = try samples(in: file)
        #expect(written.count >= 6_400)
        #expect((written.map(abs).max() ?? 1) == 0, "what arrived while muted is silence in the file")
    }

    @Test("an input with several channels keeps a mic on any one of them at full level, a pair at its own level, and never clips")
    func wideInputsMixToTheirOwnLevel() throws {
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        func mixed(_ channels: [Float], on format: AVAudioFormat) throws -> Float {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
            buffer.frameLength = 4_800
            for (index, amplitude) in channels.enumerated() {
                for frame in 0..<4_800 { buffer.floatChannelData![index][frame] = sinf(Float(frame) * 0.05) * amplitude }
            }
            let mixer = ChannelMixer(channels: Int(format.channelCount), sampleRate: 48_000, into: mono)
            let out = try #require(mixer.mix(buffer))
            return (0..<Int(out.frameLength)).map { abs(out.floatChannelData![0][$0]) }.max() ?? 0
        }
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

        #expect(abs(try mixed([0, 0.5], on: stereo) - 0.5) < 0.01, "a mic on input 2 of a two-input interface keeps its level")
        #expect(abs(try mixed([0.5, 0.5], on: stereo) - 0.5) < 0.01, "two identical channels don't double")
        let hot = try mixed([0.9, 0.9, 0.9, 0.9], on: .discrete(4))
        #expect(hot < 0.95 && hot > 0.85, "four hot inputs stay at their level instead of clipping")
    }

    @Test("a second input hovering at the floor never steps the speaker's level, and one that joins is ramped in")
    func hoveringInputDoesNotPump() throws {
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let mixer = ChannelMixer(channels: 2, sampleRate: 48_000, into: mono)
        let frames = 4_096
        var mixedOut: [Float] = []
        var peaks: [Float] = []
        for index in 0..<30 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            // −58 and −62 dBFS in turn, either side of the old hard line; from buffer 20 a second voice as loud as the first.
            let second: Float = index >= 20 ? 0.5 : (index.isMultiple(of: 2) ? 0.001_78 : 0.001_12)
            for frame in 0..<frames {
                let time = Float(index * frames + frame)
                buffer.floatChannelData![0][frame] = sinf(time * 0.05) * 0.5
                buffer.floatChannelData![1][frame] = sinf(time * 0.031) * second
            }
            let out = try #require(mixer.mix(buffer))
            let samples = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            mixedOut += samples
            peaks.append(samples.map(abs).max() ?? 0)
        }

        #expect(peaks[0..<20].allSatisfy { $0 > 0.48 && $0 < 0.52 }, "no ×1/×½ steps while the second input hovers at the floor")
        let steps = zip(mixedOut, mixedOut.dropFirst()).map { abs($1 - $0) }
        #expect((steps.max() ?? 0) < 0.06, "no jump at a buffer edge, even when the second voice joins")
    }
}

/// What a watched capture reported: its notes, and whether and how often it ended.
final class CaptureReports: Sendable {
    let notes = Awaitable<[MicInputChange]>([])
    let ends = Awaitable(0)

    func attach(to mic: MicAudioSource) async {
        await mic.whenInputChanges { [notes] change in notes.update { $0.append(change) } }
        await mic.whenCaptureEnds { [ends] in ends.increment() }
    }
}

extension MicAudioSource {
    static func watched(
        file: URL, on hardware: FakeMicHardware, clock: TestClock
    ) -> MicAudioSource {
        MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: nil, hardware: hardware.hardware,
            watch: MicWatch(clock: clock)
        )
    }
}


/// A capture file read back as its samples; one that can't be read says how big it was on disk and why.
func samples(in file: URL) throws -> [Float] {
    let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
    func unreadable(_ reason: String) -> UnreadableCapture {
        UnreadableCapture(file: file.lastPathComponent, bytes: bytes, reason: reason)
    }
    let audio: AVAudioFile
    do { audio = try AVAudioFile(forReading: file) } catch { throw unreadable("\(error)") }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)) else {
        throw unreadable("no buffer for \(audio.length) frames")
    }
    do { try audio.read(into: buffer) } catch { throw unreadable("reading \(audio.length) frames: \(error)") }
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

struct UnreadableCapture: Error, CustomStringConvertible {
    let file: String
    let bytes: Int?
    let reason: String

    var description: String { "\(file), \(bytes.map { "\($0) bytes" } ?? "not on disk"): \(reason)" }
}

private func frames(in file: URL) throws -> AVAudioFramePosition {
    try AVAudioFile(forReading: file).length
}

private func scratchWAV() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("parola-mic-watch-\(UUID().uuidString).wav")
}

/// Moves the watch's clock one tick whenever something is parked on it, feeding a buffer first when asked, until `done` holds.
func drive(
    _ clock: TestClock, also deadlines: TestClock? = nil, feed: (() -> Void)? = nil, _ what: String,
    sourceLocation: SourceLocation = #_sourceLocation, until done: () -> Bool
) async {
    let tick = MicWatch(clock: clock).tick
    await pollUntil(what, sourceLocation: sourceLocation) {
        if done() { return true }
        feed?()
        if clock.sleeperCount > 0 { clock.advance(by: tick) }
        if let deadlines, deadlines.sleeperCount > 0 { deadlines.advance(by: MicDeadline.restart) }
        return done()
    }
}

/// Lets the watch take `count` looks, each once it is parked on the clock.
func look(_ clock: TestClock, _ count: Int = 1) async {
    for _ in 0..<count {
        await clock.waitForSleeper()
        clock.advance(by: MicWatch(clock: clock).tick)
    }
}

@Suite("Microphone capture mid-take")
struct MicCaptureWatchTests {
    @Test("a new input mid-take brings the capture back on it in the same file, and says so once audio flows", .timeLimit(.minutes(1)))
    func inputChangeRestartsInPlace() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(
            formats: [.builtInMic, AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!],
            names: ["MacBook Pro Microphone", "AirPods"]
        )
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        for _ in 0..<3 { first.deliver(first.tone()) }
        await look(clock)

        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart on the new input") { hardware.engines.count == 2 }
        await drive(clock, feed: { hardware.latest?.deliver(hardware.latest!.tone()) }, "the note") { !reports.notes.value.isEmpty }

        #expect(reports.notes.value == [.switched(to: "AirPods")])
        #expect(!first.isRunning)
        let second = try #require(hardware.latest)
        #expect(second.isRunning)
        for _ in 0..<3 { second.deliver(second.tone()) }
        let url = try await mic.prepare()
        #expect(url == file)
        #expect(try frames(in: file) >= 9_000, "both inputs' audio is in the take's one file, the 24 kHz one converted to 16 kHz")
        #expect(reports.ends.value == 0)
    }

    @Test("a restart onto another sample rate taps and converts at the new rate, and the audio after it lands", .timeLimit(.minutes(1)))
    func restartOntoNewRateRebuildsTheChain() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic, AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!])
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        for _ in 0..<5 { first.deliver(first.tone(on: 0, amplitude: 0)) }
        await look(clock)

        first.move(to: MicInputSignature(deviceID: 41, sampleRate: 44_100, channels: 1))
        first.stopByItself()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart") { hardware.engines.count == 2 }
        let second = try #require(hardware.latest)
        await drive(clock, feed: { second.deliver(second.tone()) }, "audio at the new rate") { second.tapCount == 1 && mic.levelMeter.lastSound != nil }
        #expect(second.tapFormat?.sampleRate == 44_100, "the tap asks for the rate the hardware runs at now")
        for _ in 0..<5 { second.deliver(second.tone()) }
        _ = try await mic.prepare()

        let samples = try samples(in: file)
        let after = samples.dropFirst(8_000)
        #expect((after.map(abs).max() ?? 0) > 0.2, "the input's audio after the restart is in the file, not silence")
    }

    @Test("a restart from two channels onto sixteen mixes all sixteen, and the file stays as long as the take", .timeLimit(.minutes(1)))
    func restartOntoMoreChannelsRebuildsTheMix() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!, .discrete(16)])
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        for _ in 0..<5 { first.deliver(first.tone(on: 0, amplitude: 0)) }
        await look(clock)

        first.move(to: MicInputSignature(deviceID: 52, sampleRate: 48_000, channels: 16))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart") { hardware.engines.count == 2 }
        let second = try #require(hardware.latest)
        await drive(clock, feed: { second.deliver(second.tone(on: 5)) }, "audio on input 6 of 16") { mic.levelMeter.lastSound != nil }
        #expect(second.tapFormat?.channelCount == 16)
        _ = try await mic.prepare()

        let samples = try samples(in: file)
        #expect((samples.dropFirst(8_000).map(abs).max() ?? 0) > 0.2, "a mic on input 6 is heard after the switch")
        #expect(samples.count < 16_000 * 10, "no made-up stretch: the file is as long as what was delivered")
    }

    @Test("a configuration change that leaves the input as it was restarts nothing, before or after the first buffer", .timeLimit(.minutes(1)))
    func changeWithNothingDifferentIsIgnored() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let engine = try #require(hardware.latest)

        // As the engine posts about its own start, before any buffer.
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine.changeObject)
        await clock.waitForSleeper(count: 2)
        clock.advance(by: MicWatch(clock: clock).settle)
        for _ in 0..<3 {
            engine.deliver(engine.tone())
            await look(clock)
        }
        // And again once it hears; audio keeps coming before every look, so no look can read as a stall.
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine.changeObject)
        await clock.waitForSleeper(count: 2)
        engine.deliver(engine.tone())
        clock.advance(by: MicWatch(clock: clock).settle)
        for _ in 0..<3 {
            engine.deliver(engine.tone())
            await look(clock)
        }

        #expect(hardware.engines.count == 1, "no restart for a change that changed nothing")
        #expect(engine.isRunning)
        await mic.cancel()
    }

    @Test("an engine that stops with the change it posts for its own start restarts once that settles, not after the first-buffer wait", .timeLimit(.minutes(1)))
    func stoppedBeforeFirstBufferRestartsAtOnce() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let engine = try #require(hardware.latest)

        engine.stopByItself()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine.changeObject)
        await drive(clock, "the restart") { hardware.engines.count == 2 && hardware.latest?.isRunning == true }
        #expect(clock.now.offset < MicWatch(clock: clock).tick * MicWatch(clock: clock).firstBufferTicks)
        await mic.cancel()
    }

    @Test("a configuration change to another device, another rate, or an engine that stopped restarts once each", .timeLimit(.minutes(1)))
    func realChangesRestartOnce() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let moves: [(FakeMicEngine) -> Void] = [
            { $0.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1)) },
            { $0.move(to: MicInputSignature(deviceID: 41, sampleRate: 44_100, channels: 1)) },
            { $0.stopByItself() },
        ]
        for (index, move) in moves.enumerated() {
            let engine = try #require(hardware.latest)
            for _ in 0..<4 {
                engine.deliver(engine.tone())
                await look(clock)
            }
            move(engine)
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine.changeObject)
            await drive(clock, "the restart for change \(index + 1)") { hardware.engines.count == index + 2 }
            await look(clock, 2)
            #expect(hardware.engines.count == index + 2, "one restart, not a loop")
        }
        await mic.cancel()
    }

    @Test("an input that stops sending comes back with the gap kept as silence, and one that stays silent ends the capture once its budget is spent", .timeLimit(.minutes(1)))
    func stallRestartsThenEnds() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource.watched(file: file, on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await pollUntil("the first buffer to be written") { mic.levelMeter.firstReadingAt != nil }

        await drive(clock, "the restart after the stall") { hardware.engines.count == 2 }
        hardware.skipAhead(.seconds(3))
        await drive(clock, feed: { hardware.latest?.deliver(hardware.latest!.tone()) }, "the note") {
            !reports.notes.value.isEmpty
        }
        #expect(reports.notes.value == [.resumed(on: "MacBook Pro Microphone")])

        let watch = MicWatch(clock: clock)
        await drive(clock, "the end") { reports.ends.value >= 1 }
        #expect(hardware.engines.count == 2 + watch.attempts, "one budget of restarts that brought nothing back")
        await pollUntil("every engine to be stopped") { hardware.engines.allSatisfy { !$0.isRunning } }
        _ = try await mic.prepare()
        #expect(reports.ends.value == 1)
        #expect(try frames(in: file) >= 16_000 * 2 + 3_200, "the three seconds between the two inputs' buffers are in the file")
    }

    @Test("an input that changes during a pause comes back when the take resumes, not before", .timeLimit(.minutes(1)))
    func changeInPauseWaitsForResume() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        await mic.setPaused(true)

        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await clock.waitForSleeper(count: 2)
        clock.advance(by: MicWatch(clock: clock).settle)
        await look(clock, 12)
        #expect(hardware.engines.count == 1, "nothing restarts in a pause, as across a sleep")

        await mic.setPaused(false)
        #expect(hardware.engines.count == 2)
        #expect(hardware.latest?.isRunning == true)
        await mic.cancel()
    }

    @Test("a restart that fails is tried again after a backoff, and the take carries on", .timeLimit(.minutes(1)))
    func failedRestartRetries() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await look(clock)
        hardware.failNextStarts(1)

        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the retry") { hardware.engines.count == 3 && hardware.latest?.isRunning == true }
        hardware.latest?.deliver(hardware.latest!.tone())
        await look(clock, 2)
        #expect(reports.ends.value == 0, "one failed restart no longer ends the take")
        await mic.cancel()
    }

    @Test("a restart that finds no input at all ends the capture at once", .timeLimit(.minutes(1)))
    func noInputLeftEndsAtOnce() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await look(clock)
        hardware.setFormats([AVAudioFormat()])
        hardware.setHasInput(false)

        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the end") { reports.ends.value == 1 }
        #expect(hardware.engines.count == 2, "no retries against a Mac with no microphone")
        await mic.cancel()
    }

    @Test("a slow first buffer is waited for, not restarted, and a stall before any audio says nothing about resuming", .timeLimit(.minutes(1)))
    func slowFirstBufferIsWaitedFor() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let watch = MicWatch(clock: clock)

        await look(clock, watch.stallTicks * 2)
        #expect(hardware.engines.count == 1, "three seconds without a first buffer is a Bluetooth input still switching, not a stall")
        await drive(clock, "the restart for a first buffer that never came") { hardware.engines.count == 2 }
        await drive(clock, feed: { hardware.latest?.deliver(hardware.latest!.tone()) }, "audio") {
            mic.levelMeter.lastReadingAt != nil
        }
        await look(clock, 2)
        #expect(reports.notes.value.isEmpty, "the take never heard anything before, so nothing resumed")
        await mic.cancel()
    }

    @Test("a stop while a change settles, or while a restart is still opening, leaves no microphone running", .timeLimit(.minutes(1)))
    func stopDuringARestartLeavesNothingOn() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let settling = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await settling.start()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: hardware.latest!.changeObject)
        await clock.waitForSleeper(count: 2)
        await settling.cancel()
        clock.advance(by: MicWatch(clock: clock).settle)
        #expect(hardware.engines.count == 1)
        #expect(hardware.engines.allSatisfy { !$0.isRunning })

        let gate = DispatchSemaphore(value: 0)
        let opening = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: opening, clock: clock)
        try await mic.start()
        let first = try #require(opening.latest)
        first.deliver(first.tone())
        opening.hangNextStarts(1, on: gate)
        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart to begin opening") { opening.engines.count == 2 }

        await mic.cancel()
        gate.signal()
        let late = opening.engines[1]
        await pollUntil("the late engine to be torn down where it opened") { !late.hasTap && !late.isRunning }
        #expect(late.tapCount == 1)
        #expect(!opening.engines[0].isRunning)
    }

    @Test("a restart whose engine never answers leaves the capture free, counts against the budget and ends it", .timeLimit(.minutes(1)))
    func hungRestartGivesUp() async throws {
        let clock = TestClock()
        let deadlines = TestClock()
        let gate = DispatchSemaphore(value: 0)
        let hardware = FakeMicHardware(formats: [.builtInMic])
        var watch = MicWatch(clock: clock)
        watch.restartClock = deadlines
        let mic = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: scratchWAV(), sink: nil, captureMute: nil, hardware: hardware.hardware,
            watch: watch
        )
        let reports = CaptureReports()
        await reports.attach(to: mic)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await look(clock)
        hardware.hangNextStarts(10, on: gate)

        first.move(to: MicInputSignature(deviceID: 77, sampleRate: 48_000, channels: 1))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the restart to hang") { hardware.engines.count == 2 }
        #expect(await mic.inFlightURL() != nil, "the capture's actor still answers while its engine hangs")

        await drive(clock, also: deadlines, "the end") { reports.ends.value == 1 }
        #expect(reports.ends.value == 1)
        _ = try await mic.prepare()
        for _ in 0..<10 { gate.signal() }
        await mic.engineQueueDrained()
        #expect(hardware.engines.count == 2, "restarts still queued after their deadline never open the mic")
        #expect(!hardware.engines[1].isRunning, "the one that answered late is stopped where it opened")
    }

    @Test("a restarted engine that already stopped is a failed restart at once, not a wait for its first buffer", .timeLimit(.minutes(1)))
    func deadEngineAtAdoptRetries() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        first.deliver(first.tone())
        await look(clock)
        hardware.dieNextStarts(1)

        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await drive(clock, "the retry") { hardware.engines.count == 3 && hardware.latest?.isRunning == true }
        #expect(clock.now.offset < MicWatch(clock: clock).tick * MicWatch(clock: clock).firstBufferTicks)
        await mic.cancel()
    }

    @Test("an engine that won't stop doesn't hold the take: Stop finishes the file at its deadline", .timeLimit(.minutes(1)))
    func wedgedStopStillFinishesTheFile() async throws {
        let clock = TestClock()
        let deadlines = TestClock()
        let gate = DispatchSemaphore(value: 0)
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.hangStops(on: gate)
        var watch = MicWatch(clock: clock)
        watch.restartClock = deadlines
        let file = scratchWAV()
        defer { try? FileManager.default.removeItem(at: file) }
        let mic = MicAudioSource(
            deviceUID: nil, filePrefix: "", fileURL: file, sink: nil, captureMute: nil, hardware: hardware.hardware, watch: watch
        )
        try await mic.start()
        let engine = try #require(hardware.latest)
        for _ in 0..<5 { engine.deliver(engine.tone()) }
        await pollUntil("the audio to be written") { mic.levelMeter.lastReadingAt != nil }

        let preparing = GuardedTask { try await mic.prepare() }
        await deadlines.waitForSleeper()
        deadlines.advance(by: watch.stopLimit)
        let url = try #require(try await preparing.value("Stop to finish without the engine"))
        #expect(url == file)
        #expect(try frames(in: file) >= 6_400, "the header was written although the engine still holds the file's writer")
        gate.signal()
    }

    @Test("a first start that hangs leaves the capture free, and a cancel meanwhile leaves nothing open", .timeLimit(.minutes(1)))
    func hungFirstStartIsCancellable() async throws {
        let clock = TestClock()
        let gate = DispatchSemaphore(value: 0)
        let hardware = FakeMicHardware(formats: [.builtInMic])
        hardware.hangNextStarts(1, on: gate)
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        let starting = GuardedTask { try await mic.start() }
        await pollUntil("the start to reach the hardware") { hardware.engines.count == 1 }

        #expect(await mic.inFlightURL() == nil, "the actor answers while the first start hangs")
        await mic.cancel()
        gate.signal()

        await #expect(throws: CancellationError.self) { try await starting.value("the start to give up") }
        let engine = try #require(hardware.latest)
        await pollUntil("the late engine to be torn down") { !engine.hasTap && !engine.isRunning }
    }
}

/// A capture whose start never returns, as a HAL call into a wedged coreaudiod doesn't.
private actor HangingCapture: LiveAudioSource {
    let entered = Awaitable(false)
    let cancelled = Awaitable(false)
    private var hung: CheckedContinuation<Void, Never>?

    func start() async throws {
        await withCheckedContinuation { hung = $0; entered.fire() }
    }

    func prepare() async throws -> URL { URL(fileURLWithPath: "/dev/null") }

    /// Lets the hung start return, as the HAL call finally does.
    func cancel() async {
        hung?.resume()
        hung = nil
        cancelled.fire()
    }
}

@Suite("Microphone deadlines")
struct MicDeadlineTests {
    @Test("a start that never returns gives up at its deadline with the fixed sentence", .timeLimit(.minutes(1)))
    func hungStartGivesUp() async throws {
        let clock = TestClock()
        let capture = HangingCapture()
        let starting = GuardedTask { try await capture.start(within: MicDeadline.start, clock: clock) }
        await capture.entered.wait("the start to begin")
        await clock.waitForSleeper()
        clock.advance(by: MicDeadline.start)

        await #expect(throws: MicrophoneUnavailable(.noResponse)) { try await starting.value("the start to give up") }
        await capture.cancelled.wait("the hung start to be cancelled once it returns")
    }

    @Test("a cancelled start that never returns ends as cancelled, not as a microphone that did not answer", .timeLimit(.minutes(1)))
    func cancelledHungStartIsNotATimeout() async throws {
        let clock = TestClock()
        let capture = HangingCapture()
        let starting = GuardedTask { try await capture.start(within: MicDeadline.start, clock: clock) }
        await capture.entered.wait("the start to begin")
        await clock.waitForSleeper()
        starting.cancel()
        clock.advance(by: MicDeadline.start)

        await #expect(throws: CancellationError.self) { try await starting.value("the cancelled start to give up") }
        await capture.cancelled.wait("the hung start to be cancelled once it returns")
    }
}

