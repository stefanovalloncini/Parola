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
    func deliver(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let block = lock.withLock({ block }) else { return false }
        block(buffer, AVAudioTime(hostTime: mach_absolute_time()))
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
        MicAudioSource(deviceUID: nil, filePrefix: "", fileURL: nil, sink: sink, captureMute: nil, hardware: hardware.hardware)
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
