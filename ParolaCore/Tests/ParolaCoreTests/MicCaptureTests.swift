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
    let tapFormat: AVAudioFormat
    let failsToStart: Bool
    let changeObject: AnyObject = NSObject()

    init(format: AVAudioFormat, failsToStart: Bool = false) {
        self.tapFormat = format
        self.failsToStart = failsToStart
    }

    var isRunning: Bool { lock.withLock { running } }
    var tapCount: Int { lock.withLock { taps } }

    func installTap(bufferSize: AVAudioFrameCount, format: AVAudioFormat, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        lock.withLock {
            self.block = block
            taps += 1
        }
    }

    func removeTap() {
        lock.withLock { block = nil }
    }

    func start() throws {
        if failsToStart { throw NSError(domain: NSOSStatusErrorDomain, code: -10868) }
        lock.withLock { running = true }
    }

    func stop() {
        lock.withLock { running = false }
    }

    /// Feeds one buffer through the tap, as the hardware would; false once no tap is installed.
    @discardableResult
    func deliver(_ buffer: AVAudioPCMBuffer, hostTime: UInt64 = mach_absolute_time()) -> Bool {
        guard let block = lock.withLock({ block }) else { return false }
        block(buffer, AVAudioTime(hostTime: hostTime))
        return true
    }

    /// A tenth of a second at the tap's format, with a tone on `channel` and silence on the others.
    func tone(on channel: Int = 0) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(tapFormat.sampleRate / 10)
        let buffer = AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: frames)!
        buffer.frameLength = frames
        for ch in 0..<Int(tapFormat.channelCount) {
            for frame in 0..<Int(frames) {
                buffer.floatChannelData![ch][frame] = ch == channel ? sinf(Float(frame) * 0.05) * 0.5 : 0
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

    init(formats: [AVAudioFormat], names: [String] = ["MacBook Pro Microphone"]) {
        self.formats = formats
        self.names = names
    }

    var engines: [FakeMicEngine] { lock.withLock { opened } }
    var latest: FakeMicEngine? { engines.last }

    func setHasInput(_ value: Bool) { lock.withLock { input = value } }
    func setFormats(_ value: [AVAudioFormat]) { lock.withLock { formats = value } }
    func setNames(_ value: [String]) { lock.withLock { names = value } }
    func failNextStarts(_ count: Int) { lock.withLock { failingStarts = count } }

    var hardware: MicHardware {
        MicHardware(
            openInput: { [self] _ in open() },
            hasInput: { [self] _ in lock.withLock { input } },
            inputName: { [self] _ in lock.withLock { names.first } }
        )
    }

    private func open() -> FakeMicEngine {
        lock.withLock {
            let format = formats.count > 1 ? formats.removeFirst() : formats[0]
            if names.count > 1, !opened.isEmpty { names.removeFirst() }
            let fails = failingStarts > 0
            if fails { failingStarts -= 1 }
            let engine = FakeMicEngine(format: format, failsToStart: fails)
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
    @Test("an input macOS hands over at 0 Hz fails with its own sentence and is never tapped")
    func unusableInputsFailBeforeTheTap() async throws {
        let hardware = FakeMicHardware(formats: [AVAudioFormat()])
        let mic = MicAudioSource.sampling(into: { _ in }, on: hardware)

        await #expect(throws: MicrophoneUnavailable(.noSignal)) { try await mic.start() }
        hardware.setHasInput(false)
        await #expect(throws: MicrophoneUnavailable(.noInput)) { try await mic.start() }
        #expect(hardware.engines.allSatisfy { $0.tapCount == 0 }, "a tap on a 0 Hz format raises an exception nothing catches")

        #expect(MicInputCheck.problem(of: .discrete(4), hasInput: { true }) == nil, "a wide input is mixed down, not refused")
        let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: false)!
        #expect(MicInputCheck.problem(of: int16, hasInput: { true }) == .unusableFormat)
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

extension FakeMicEngine {
    /// A buffer whose first sample was heard `ago` before now, as the hardware stamps it.
    func deliver(_ buffer: AVAudioPCMBuffer, heard ago: Duration) {
        deliver(buffer, hostTime: mach_absolute_time() - AVAudioTime.hostTime(forSeconds: ago / .seconds(1)))
    }
}

private func frames(in file: URL) throws -> AVAudioFramePosition {
    try AVAudioFile(forReading: file).length
}

private func scratchWAV() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("parola-mic-watch-\(UUID().uuidString).wav")
}

@Suite("Microphone capture mid-take")
struct MicCaptureWatchTests {
    /// Lets the watch take one look: it is parked on the clock, then the clock moves one tick.
    private static func tick(_ clock: TestClock, sleepers: Int = 1) async {
        await clock.waitForSleeper(count: sleepers)
        clock.advance(by: MicWatch(clock: clock).tick)
    }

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

        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await Self.tick(clock, sleepers: 2)
        await pollUntil("the restart on the new input") { hardware.engines.count == 2 }
        let second = try #require(hardware.latest)
        for _ in 0..<3 { second.deliver(second.tone()) }
        await Self.tick(clock)

        await reports.notes.wait(until: { !$0.isEmpty }, "the note")
        #expect(reports.notes.value == [.switched(to: "AirPods")])
        #expect(!first.isRunning)
        #expect(second.isRunning)
        let url = try await mic.prepare()
        #expect(url == file)
        #expect(try frames(in: file) >= 8_000, "both inputs' audio is in the take's one file")
        #expect(reports.ends.value == 0)
    }

    @Test("an input that stops sending comes back once with the gap kept as silence, and one that stays silent ends the capture once", .timeLimit(.minutes(1)))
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
        first.deliver(first.tone(), heard: .seconds(3))
        await Self.tick(clock)

        for _ in 0..<MicWatch(clock: clock).stallTicks { await Self.tick(clock) }
        await pollUntil("the restart after the stall") { hardware.engines.count == 2 }
        let second = try #require(hardware.latest)
        second.deliver(second.tone(), heard: .zero)
        await Self.tick(clock)
        await reports.notes.wait(until: { !$0.isEmpty }, "the note")
        #expect(reports.notes.value == [.resumed(on: "MacBook Pro Microphone")])

        let watch = MicWatch(clock: clock)
        for _ in 0..<((watch.attempts + 1) * watch.stallTicks) { await Self.tick(clock) }
        await reports.ends.wait(atLeast: 1, "the end")
        #expect(hardware.engines.count == 2 + watch.attempts)
        #expect(hardware.engines.allSatisfy { !$0.isRunning })
        _ = try await mic.prepare()
        #expect(reports.ends.value == 1)
        #expect(try frames(in: file) >= 16_000 * 2 + 3_200, "the three seconds between the two buffers are in the file")
    }

    @Test("an input that changes during a pause comes back when the take resumes, not before", .timeLimit(.minutes(1)))
    func changeInPauseWaitsForResume() async throws {
        let clock = TestClock()
        let hardware = FakeMicHardware(formats: [.builtInMic])
        let mic = MicAudioSource.watched(file: scratchWAV(), on: hardware, clock: clock)
        try await mic.start()
        let first = try #require(hardware.latest)
        await mic.setPaused(true)

        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: first.changeObject)
        await Self.tick(clock, sleepers: 2)
        for _ in 0..<5 { await Self.tick(clock) }
        #expect(hardware.engines.count == 1, "nothing restarts in a pause, as across a sleep")

        await mic.setPaused(false)
        #expect(hardware.engines.count == 2)
        #expect(hardware.latest?.isRunning == true)
        await mic.cancel()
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
}
