import Foundation
import AVFoundation

#if canImport(CoreAudio)
import CoreAudio
#endif

/// Why a microphone can't record, each with the one sentence front ends show for it.
public enum MicInputProblem: Sendable, Equatable, CaseIterable {
    /// The Mac has no input device: a desktop with no mic, or a closed lid that cuts the built-in one.
    case noInput
    /// An input is there but macOS hands it over at 0 Hz or with no channels, as it does for a grant it no longer honours.
    case noSignal
    /// The input's format can't be converted to what transcription reads.
    case unusableFormat
    /// The audio engine refused to start on the input.
    case didNotStart
    /// The start, or the restart after a wake, didn't come back in time.
    case noResponse
    /// The input stopped sending mid-take and couldn't be brought back.
    case stoppedSending

    public var text: String {
        switch self {
        case .noInput: FixedFailureText.microphoneMissing
        case .noSignal: FixedFailureText.microphoneSilent
        case .unusableFormat: FixedFailureText.microphoneFormatUnusable
        case .didNotStart: FixedFailureText.microphoneNotStarted
        case .noResponse: FixedFailureText.microphoneNoResponse
        case .stoppedSending: FixedFailureText.microphoneStoppedSending
        }
    }

    /// Whether `text` is one of these sentences, or one of the older microphone ones, so a front end can point at the microphone's settings.
    public static func isMicrophoneFailure(_ text: String) -> Bool {
        text == FixedFailureText.microphoneUnavailable || allCases.contains { $0.text == text }
    }
}

extension MicInputProblem: LogSafe {
    public var logToken: String { String(describing: self) }
}

/// How long a microphone gets to come up, or to come back after a wake, before the take gives up on it: a HAL call can hang.
public enum MicDeadline {
    public static let start: Duration = .seconds(10)
    public static let restart: Duration = .seconds(10)
    /// Stop waits this long for the engine to let go; past it the take finishes without it.
    public static let stop: Duration = .seconds(3)
}

public extension LiveAudioSource {
    /// Starts the capture, or gives up after `limit` with `MicrophoneUnavailable(.noResponse)`; a start still hanging then is cancelled once it returns.
    func start(within limit: Duration, clock: any Clock<Duration> = ContinuousClock()) async throws {
        let started: Result<Void, any Error>? = await AsyncTimeout.run(limit, clock: clock) {
            do {
                try await self.start()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        switch started {
        case .success?:
            return
        case .failure(let error)?:
            throw error
        case nil:
            Task { await self.cancel() }
            try Task.checkCancellation()
            ParolaLog.error(.audioCapture, "the microphone did not start in time")
            throw MicrophoneUnavailable(.noResponse)
        }
    }
}

/// What a capture that brought itself back tells the person, once audio flows again.
public enum MicInputChange: Sendable, Equatable {
    /// The input changed under the capture, as when AirPods connect, and it carries on from this one.
    case switched(to: String)
    /// The input stopped sending, and the capture carries on from this one.
    case resumed(on: String?)
}

/// What moving a running capture onto another input came to.
public enum MicSwitchOutcome: Sendable, Equatable {
    /// The capture records from the input it was moved to, named.
    case switched(to: String?)
    /// That input didn't start, and the capture is back on the one it had, named.
    case keptPrevious(String?)
    /// Neither came up: the capture ended as one whose input stops for good does, or stayed ended when it already had.
    case stopped
    /// The capture isn't running, or can't move inputs.
    case unavailable
}

/// How a capture keeps watch on its input mid-take; none on iOS, where the system's own interruptions decide.
struct MicWatch: Sendable {
    var clock: any Clock<Duration>
    /// How often it looks at the tap.
    var tick: Duration = .milliseconds(500)
    /// Looks in a row with no buffer, once audio has flowed since the last start, before the capture counts as stalled.
    var stallTicks = 3
    /// Looks a fresh start gets for its first buffer, as a Bluetooth input can take seconds to switch profiles.
    var firstBufferTicks = 9
    /// How long a configuration change settles before the restart, as AirPods take a moment to switch profiles.
    var settle: Duration = .milliseconds(500)
    /// Restarts in a row that bring no audio back, whatever set them off, before the capture gives up.
    var attempts = 3
    /// The waits before retrying a restart that failed: the first retry, then every later one.
    var backoff: [Duration] = [.milliseconds(500), .seconds(1)]
    /// How long a restart's engine build and start get before it counts as failed; the build runs off the capture's actor.
    var restartLimit: Duration = MicDeadline.restart
    /// The same for the first start, and for Stop's teardown.
    var startLimit: Duration = MicDeadline.start
    var stopLimit: Duration = MicDeadline.stop
    /// What the engine deadlines are timed on: the real clock, so a test's clock for the watch never fires one.
    var restartClock: any Clock<Duration> = ContinuousClock()

    func backoff(after failures: Int) -> Duration {
        backoff.isEmpty ? .zero : backoff[min(max(failures - 1, 0), backoff.count - 1)]
    }

    static var live: MicWatch? {
        #if os(macOS)
        MicWatch(clock: ContinuousClock())
        #else
        nil
        #endif
    }
}

/// A microphone that can't record; its description is the problem's fixed sentence.
public struct MicrophoneUnavailable: LocalizedError, Equatable, Sendable {
    public let problem: MicInputProblem

    public init(_ problem: MicInputProblem) {
        self.problem = problem
    }

    public var errorDescription: String? { problem.text }
}

/// What a capture checks on its input before it taps it: a tap on a 0 Hz or zero-channel format raises an exception no `catch` sees.
enum MicInputCheck {
    /// Nil when the hardware format can be tapped: any rate and any number of channels, in any sample format, since the tap asks
    /// for float at the hardware's own rate and channel count. `hasInput` is read only for a format that fails.
    static func problem(of hardware: AVAudioFormat, hasInput: () -> Bool) -> MicInputProblem? {
        problem(sampleRate: hardware.sampleRate, channels: hardware.channelCount, isFloat: true, isInterleaved: false, hasInput: hasInput)
    }

    /// Standard deinterleaved float at the hardware's own rate and channel count: what a tap asks the input node for, so a node
    /// whose client format was left over from the previous device is set straight. Nil for a format no tap can take.
    static func tapFormat(for hardware: AVAudioFormat) -> AVAudioFormat? {
        let channels = hardware.channelCount
        guard hardware.sampleRate > 0, hardware.sampleRate.isFinite, channels > 0 else { return nil }
        if channels <= 2 { return AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: channels) }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channelLayout: layout)
    }

    static func problem(
        sampleRate: Double, channels: AVAudioChannelCount, isFloat: Bool, isInterleaved: Bool, hasInput: () -> Bool
    ) -> MicInputProblem? {
        guard sampleRate > 0, sampleRate.isFinite, channels > 0 else { return hasInput() ? .noSignal : .noInput }
        guard isFloat, !isInterleaved else { return .unusableFormat }
        return nil
    }
}

/// What an engine's input is: the device under it and the hardware format. A configuration change that leaves all three as
/// they were changed nothing a capture needs to restart for.
struct MicInputSignature: Equatable, Sendable {
    var deviceID: UInt32?
    var sampleRate: Double
    var channels: UInt32
}

/// How a microphone is connected and how late its device says it hands sound over, for the log. Never the device's name.
struct MicLink: Sendable, Equatable {
    enum Kind: String, LogSafe {
        case builtIn, usb, bluetooth, virtual, aggregate, other

        var logToken: String { rawValue }
    }

    var kind = Kind.other
    /// The device's safety offset and its buffer, in milliseconds; nil when it doesn't say.
    var statedDelay: Int?
}

/// The input side of an audio engine, as a microphone capture drives it; tests stand in for the hardware.
protocol MicInputEngine: AnyObject {
    /// The input's format on the hardware side, read after the device is set. Every start builds its tap, mix and converter
    /// from it: the node's client format can still be the previous device's.
    var hardwareFormat: AVAudioFormat { get }
    /// The device and hardware format the input is on now.
    var signature: MicInputSignature { get }
    var isRunning: Bool { get }
    /// The object the engine posts `AVAudioEngineConfigurationChange` from.
    var changeObject: AnyObject { get }
    func installTap(bufferSize: AVAudioFrameCount, format: AVAudioFormat, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void)
    func removeTap()
    func start() throws
    func stop()
}

/// The microphone hardware a capture opens: `live` is CoreAudio and AVAudioEngine.
struct MicHardware: Sendable {
    /// An engine on the input `deviceUID` names, or on the default input when it is nil, or gone and not `exact`.
    var openInput: @Sendable (_ deviceUID: String?, _ exact: Bool) throws -> any MicInputEngine
    /// Whether there is an input to record from: the one `deviceUID` names, or a default one.
    var hasInput: @Sendable (_ deviceUID: String?) -> Bool
    /// The name of the input a capture on `deviceUID` records from.
    var inputName: @Sendable (_ deviceUID: String?) -> String?
    /// The host time now, which the capture counts pauses and arrivals on; it stands still while the Mac sleeps, as a take does.
    var hostNow: @Sendable () -> UInt64 = { mach_absolute_time() }
    /// What the input `deviceUID` names says of itself, and the device its engine runs on. It may never answer.
    var link: @Sendable (_ deviceUID: String?, _ engineDevice: UInt32?) -> MicLink = { _, _ in MicLink() }

    static let live = MicHardware(
        openInput: { try AudioEngineInput(deviceUID: $0, exact: $1) },
        hasInput: { uid in
            #if canImport(CoreAudio) && os(macOS)
            if let uid, !uid.isEmpty, AudioDevices.deviceID(forUID: uid) != nil { return true }
            guard let id = AudioDevices.defaultInputDeviceID() else { return false }
            return id != AudioObjectID(kAudioObjectUnknown)
            #else
            return true
            #endif
        },
        inputName: { uid in
            let devices = AudioDevices.inputDevices()
            return AudioDevices.name(forUID: uid, in: devices) ?? AudioDevices.name(forUID: nil, in: devices)
        },
        link: { AudioDevices.link(ofInput: $0, engineDevice: $1) }
    )
}

/// An AVAudioEngine whose input node is the capture's; one per start, since a restart builds a fresh one.
final class AudioEngineInput: MicInputEngine {
    private let engine = AVAudioEngine()

    init(deviceUID: String?, exact: Bool = false) throws {
        if let uid = deviceUID, !uid.isEmpty {
            try MicAudioSource.applyInputDevice(uid: uid, to: engine.inputNode, exact: exact)
        }
    }

    var hardwareFormat: AVAudioFormat { engine.inputNode.inputFormat(forBus: 0) }
    var isRunning: Bool { engine.isRunning }

    var signature: MicInputSignature {
        let hardware = hardwareFormat
        return MicInputSignature(deviceID: currentDevice, sampleRate: hardware.sampleRate, channels: hardware.channelCount)
    }

    private var currentDevice: UInt32? {
        #if canImport(CoreAudio) && os(macOS)
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
        return status == noErr ? device : nil
        #else
        return nil
        #endif
    }
    var changeObject: AnyObject { engine }

    func installTap(bufferSize: AVAudioFrameCount, format: AVAudioFormat, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        engine.inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format, block: block)
    }

    func removeTap() {
        engine.inputNode.removeTap(onBus: 0)
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.stop()
    }
}
