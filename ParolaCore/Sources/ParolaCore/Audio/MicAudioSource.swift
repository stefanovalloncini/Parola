import Foundation
import AVFoundation
import os

#if canImport(CoreAudio)
import CoreAudio
#endif

/// Records microphone input to a temporary WAV file (16 kHz mono Float32 — Whisper's expected format), or hands the
/// same samples to a sink. Every microphone capture comes through here, so its input check runs before every tap.
///
/// Lifecycle: `start()` to begin, `prepare()` to stop and return the file URL,
/// or `cancel()` to stop and discard.
public actor MicAudioSource: LiveAudioSource {
    private static let tapChunksPerMinuteAt48kHz = 700
    private static let maxBufferedTapChunks = 3 * tapChunksPerMinuteAt48kHz
    private var engine: (any MicInputEngine)?
    private let hardware: MicHardware
    private let preferredDeviceUID: String?
    private let filePrefix: String
    private let fileURL: URL?
    private let sink: (@Sendable ([Float]) -> Void)?
    private let captureMute: CaptureMute?
    private var session: Session?
    private var outputScratch: AVAudioPCMBuffer?
    private let tee = CaptureTee()
    public nonisolated let levelMeter = LevelMeter()
    private let watch: MicWatch?
    private let pulse = TapPulse()
    private var paused = false
    private var observer: (any NSObjectProtocol)?
    private var watching: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var lastPulse = 0
    private var quietTicks = 0
    private var stallRestarts = 0
    private var restartWhenResumed = false
    private var pendingNote: MicInputChange?
    private var inputName: String?
    private var ended = false
    private var endHandler: (@Sendable () -> Void)?
    private var inputHandler: (@Sendable (MicInputChange) -> Void)?
    private var lastWrittenEnd: ContinuousClock.Instant?
    private var fillFrom: ContinuousClock.Instant?
    private static let longestFilledGap: Duration = .seconds(30)

    private struct Session {
        var outputURL: URL?
        var converter: AVAudioConverter
        var outputFormat: AVAudioFormat
        var writer: CaptureFileWriter
        var bufferContinuation: AsyncStream<BufferBox>.Continuation
        var consumerTask: Task<Void, Never>
    }

    /// `filePrefix` names the file after its purpose, which is how a sweep tells a take from dictation scratch;
    /// `fileURL`, when given, is the file itself, as for a meeting's microphone track named after its take.
    /// `captureMute`, when given, silences the audio it names before it reaches the file.
    public init(deviceUID: String? = nil, filePrefix: String = "parola-mic", fileURL: URL? = nil, captureMute: CaptureMute? = nil) {
        self.init(
            deviceUID: deviceUID, filePrefix: filePrefix, fileURL: fileURL, sink: nil, captureMute: captureMute, hardware: .live,
            watch: .live
        )
    }

    /// Hands the converted samples to `sink` instead of writing a file, as a live take's or a caption's microphone does; there is nothing to prepare or keep.
    public init(deviceUID: String? = nil, samples sink: @escaping @Sendable ([Float]) -> Void, captureMute: CaptureMute? = nil) {
        self.init(
            deviceUID: deviceUID, filePrefix: "", fileURL: nil, sink: sink, captureMute: captureMute, hardware: .live, watch: .live
        )
    }

    init(
        deviceUID: String?, filePrefix: String, fileURL: URL?, sink: (@Sendable ([Float]) -> Void)?, captureMute: CaptureMute?,
        hardware: MicHardware, watch: MicWatch?
    ) {
        self.watch = watch
        self.preferredDeviceUID = deviceUID
        self.filePrefix = filePrefix
        self.fileURL = fileURL
        self.sink = sink
        self.captureMute = captureMute
        self.hardware = hardware
    }

    public func inFlightURL() async -> URL? { session?.outputURL }

    public func setPaused(_ paused: Bool) async {
        self.paused = paused
        session?.writer.setPaused(paused)
        guard !paused else {
            // A pause is a cut in the take, not a gap to fill.
            lastWrittenEnd = nil
            fillFrom = nil
            quietTicks = 0
            return
        }
        session?.converter.reset()
        // An input that changed or died during the pause comes back with the take.
        if restartWhenResumed || engine?.isRunning == false {
            restartWhenResumed = false
            recover(.inputChanged)
        }
    }

    public func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        guard !ended else {
            handler()
            return
        }
        endHandler = handler
    }

    public func whenInputChanges(_ handler: @escaping @Sendable (MicInputChange) -> Void) async {
        inputHandler = handler
    }

    public func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee.set(tee)
    }

    public func start() throws {
        guard session == nil else { return }

        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            ParolaLog.fault(.audioCapture, "could not build the capture format")
            throw ParolaError.captureUnavailable("could not create 16 kHz mono Float32 format")
        }

        let url: URL?
        let writer: CaptureFileWriter
        if let sink {
            url = nil
            writer = .forwarding(to: sink)
        } else {
            let file = try fileURL.map { requested in
                try FileManager.default.createDirectory(at: requested.deletingLastPathComponent(), withIntermediateDirectories: true)
                return requested
            } ?? RecordingScratch.fileURL(prefix: filePrefix)
            url = file
            writer = CaptureFileWriter(file: try AVAudioFile(
                forWriting: file,
                settings: outFormat.settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            ), tee: tee)
        }

        ended = false
        stallRestarts = 0
        pendingNote = nil
        lastWrittenEnd = nil
        fillFrom = nil
        let (stream, cont) = AsyncStream<BufferBox>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.maxBufferedTapChunks)
        )
        let converter: AVAudioConverter
        do {
            converter = try startEngine(writing: writer, into: cont, converting: outFormat)
        } catch {
            cont.finish()
            if let url { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        let consumer = Task { [weak self] in
            for await box in stream {
                await self?.write(box: box)
            }
        }
        session = Session(
            outputURL: url,
            converter: converter,
            outputFormat: outFormat,
            writer: writer,
            bufferContinuation: cont,
            consumerTask: consumer
        )
        startWatching()
    }

    /// Brings the engine back after the system stopped it, on whatever input is there now; the session's file, writer, stream and consumer stay.
    public func restartCapture() async throws {
        guard !ended else { return }
        restartWhenResumed = false
        try restartEngine()
    }

    private func restartEngine() throws {
        guard let current = session else { return }
        engine?.removeTap()
        engine?.stop()
        quietTicks = 0
        // Only a take that records through the restart has a gap to fill; one restarted while paused resumes at a cut.
        if !paused { fillFrom = lastWrittenEnd }
        let converter = try startEngine(writing: current.writer, into: current.bufferContinuation, converting: current.outputFormat)
        session?.converter = converter
        lastPulse = pulse.beats
    }

    /// Builds an engine on the current input, checks its format, taps it into `continuation` and starts it. A first start and a restart both come here, so the code that runs after a sleep is the code every Record runs.
    private func startEngine(
        writing writer: CaptureFileWriter,
        into continuation: AsyncStream<BufferBox>.Continuation,
        converting outFormat: AVAudioFormat
    ) throws -> AVAudioConverter {
        let fresh: any MicInputEngine
        do {
            fresh = try hardware.openInput(preferredDeviceUID)
        } catch let unavailable as MicrophoneUnavailable {
            throw unavailable
        } catch {
            ParolaLog.error(.audioCapture, "could not open the microphone input", [.error: .error(error)])
            throw MicrophoneUnavailable(.didNotStart)
        }
        let tapFormat = fresh.tapFormat
        let hardware = hardware, uid = preferredDeviceUID
        if let problem = MicInputCheck.problem(of: tapFormat, hasInput: { hardware.hasInput(uid) }) {
            ParolaLog.error(
                .audioCapture, "microphone input can't be tapped",
                [.count: .int(Int(tapFormat.channelCount)), .stage: .safe(problem)]
            )
            throw MicrophoneUnavailable(problem)
        }
        // A converter drops every channel past the second, so a wider input is summed to one at its own rate first.
        let mixFormat: AVAudioFormat? = tapFormat.channelCount > 2
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: tapFormat.sampleRate, channels: 1, interleaved: false)
            : nil
        guard let converter = AVAudioConverter(from: mixFormat ?? tapFormat, to: outFormat) else {
            ParolaLog.fault(.audioCapture, "could not create the audio converter")
            throw MicrophoneUnavailable(.unusableFormat)
        }
        converter.downmix = true

        let pulse = pulse
        fresh.installTap(bufferSize: 4096, format: tapFormat) { buffer, time in
            pulse.beat()
            guard !writer.isPaused else { return }
            let copied = if let mixFormat { Self.mixedDown(buffer, into: mixFormat) } else { Self.copy(buffer) }
            guard let copy = copied else { return }
            let capturedAt = time.isHostTimeValid ? Self.instant(ofHostTime: time.hostTime) : nil
            if case .dropped = continuation.yield(BufferBox(buffer: copy, capturedAt: capturedAt)) {
                writer.noteDrop()
            }
        }

        do {
            try fresh.start()
        } catch {
            ParolaLog.error(.audioCapture, "audio engine failed to start", [.error: .error(error)])
            fresh.removeTap()
            throw MicrophoneUnavailable(.didNotStart)
        }
        engine = fresh
        observe(fresh)
        if watch != nil { inputName = hardware.inputName(preferredDeviceUID) }
        return converter
    }

    private enum Cause {
        case inputChanged, stalled
    }

    /// The engine posts a configuration change when it stops itself for a new input, sample rate or channel count.
    private func observe(_ input: any MicInputEngine) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard watch != nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: input.changeObject, queue: nil
        ) { [weak self] _ in
            Task { await self?.inputChanged() }
        }
    }

    /// Once the change settles, as AirPods take a moment to switch profiles, the capture comes back on the input there is now.
    private func inputChanged() {
        guard let watch, session != nil, !ended else { return }
        ParolaLog.notice(.audioCapture, "the microphone's input changed")
        settling?.cancel()
        settling = Task { [weak self] in
            guard (try? await watch.clock.sleep(for: watch.settle)) != nil else { return }
            await self?.recover(.inputChanged)
        }
    }

    private func startWatching() {
        guard let watch, watching == nil else { return }
        lastPulse = pulse.beats
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard (try? await watch.clock.sleep(for: watch.tick)) != nil else { return }
                guard let self, await self.watchTick() else { return }
            }
        }
    }

    /// One look at the tap: audio since the last look clears the stall count and tells any note a restart left; a recording capture with none for `stallTicks` looks comes back once more. False once there is nothing left to watch.
    private func watchTick() -> Bool {
        guard let watch, session != nil, !ended else { return false }
        let beats = pulse.beats
        guard beats == lastPulse else {
            lastPulse = beats
            quietTicks = 0
            stallRestarts = 0
            if let note = pendingNote {
                pendingNote = nil
                inputHandler?(note)
            }
            return true
        }
        guard !paused else {
            quietTicks = 0
            return true
        }
        quietTicks += 1
        guard quietTicks >= watch.stallTicks else { return true }
        ParolaLog.notice(.audioCapture, "the microphone stopped sending buffers")
        recover(.stalled)
        return true
    }

    /// Restarts the engine on whatever input is there now and keeps the take; an input that can't come back, or that stays silent through `attempts` restarts, ends the capture.
    private func recover(_ cause: Cause) {
        guard let watch, session != nil, !ended else { return }
        guard !paused else {
            restartWhenResumed = true
            return
        }
        if cause == .stalled {
            stallRestarts += 1
            guard stallRestarts <= watch.attempts else {
                captureEnded()
                return
            }
        }
        let before = inputName
        do {
            try restartEngine()
        } catch {
            ParolaLog.error(.audioCapture, "the microphone did not come back", [.error: .error(error)])
            captureEnded()
            return
        }
        switch cause {
        case .inputChanged:
            pendingNote = inputName != before ? inputName.map { .switched(to: $0) } : nil
        case .stalled:
            pendingNote = .resumed(on: inputName)
        }
    }

    /// The input is gone: the engine stops, what was written stays for `prepare()`, and the end handler hears it once.
    private func captureEnded() {
        guard !ended else { return }
        ended = true
        pendingNote = nil
        ParolaLog.error(.audioCapture, "the microphone stopped sending audio")
        engine?.removeTap()
        engine?.stop()
        stopWatching()
        let handler = endHandler
        endHandler = nil
        handler?()
    }

    private func stopWatching() {
        watching?.cancel()
        watching = nil
        settling?.cancel()
        settling = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Every channel summed into one, clipped to full scale: an interface's mic can sit on any of its inputs.
    static func mixedDown(_ buffer: AVAudioPCMBuffer, into mono: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard
            buffer.frameLength > 0,
            let src = buffer.floatChannelData,
            let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
            let dst = out.floatChannelData?[0]
        else { return nil }
        out.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        for frame in 0..<Int(buffer.frameLength) {
            var sum: Float = 0
            for channel in 0..<channels { sum += src[channel][frame] }
            dst[frame] = min(1, max(-1, sum))
        }
        return out
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard
            buffer.frameLength > 0,
            let src = buffer.floatChannelData,
            let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
            let dst = copy.floatChannelData
        else { return nil }
        copy.frameLength = buffer.frameLength
        let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size
        for ch in 0..<Int(buffer.format.channelCount) { memcpy(dst[ch], src[ch], bytes) }
        return copy
    }

    /// The continuous-clock moment of a host time, which is how a tap stamps its buffer's first sample.
    static func instant(
        ofHostTime hostTime: UInt64, now: UInt64 = mach_absolute_time(), clockNow: ContinuousClock.Instant = .now
    ) -> ContinuousClock.Instant {
        guard now > hostTime else { return clockNow }
        return clockNow - .seconds(AVAudioTime.seconds(forHostTime: now - hostTime))
    }

    private func write(box: BufferBox) {
        levelMeter.record(AudioLevel.normalised(of: box.buffer), capturedAt: box.capturedAt)

        guard let current = session else { return }
        // A buffer queued before a restart came from another input; a converter built for a different format isn't safe with it.
        guard box.buffer.format == current.converter.inputFormat, !current.writer.isPaused else { return }
        let heardAt = box.capturedAt ?? .now
        if let from = fillFrom {
            fillFrom = nil
            writeSilence(lasting: from.duration(to: heardAt), into: current)
        }
        lastWrittenEnd = heardAt + .seconds(Double(box.buffer.frameLength) / box.buffer.format.sampleRate)
        guard let outBuffer = StreamChunkConverter.convert(
            chunk: box.buffer,
            with: current.converter,
            to: current.outputFormat,
            reusing: &outputScratch
        ) else { return }
        if let captureMute, let channel = outBuffer.floatChannelData?[0] {
            let samples = UnsafeMutableBufferPointer(start: channel, count: Int(outBuffer.frameLength))
            if let first = box.capturedAt {
                captureMute.silence(samples, startingAt: first)
            } else {
                captureMute.silence(samples, endingAt: .now)
            }
        }
        current.writer.write(outBuffer)
    }

    /// The stretch a restart lost is written as silence, so what follows stays where it was said on the take's clock and against a meeting's other side.
    private func writeSilence(lasting gap: Duration, into current: Session) {
        guard gap > .milliseconds(50), gap < Self.longestFilledGap else { return }
        let frames = AVAudioFrameCount(gap / .seconds(1) * current.outputFormat.sampleRate)
        guard let silence = AVAudioPCMBuffer(pcmFormat: current.outputFormat, frameCapacity: frames),
              let channel = silence.floatChannelData?[0] else { return }
        silence.frameLength = frames
        channel.update(repeating: 0, count: Int(frames))
        current.writer.write(silence)
    }

    public func prepare() async throws -> URL {
        guard let current = session else {
            throw ParolaError.captureUnavailable("recording was not started")
        }
        guard let url = current.outputURL else {
            await stop()
            throw ParolaError.captureUnavailable("a sample capture keeps no file")
        }
        let writer = current.writer
        await stop()
        if let failure = writer.failure {
            ParolaLog.error(
                .audioRecording,
                "take cut short by a write failure",
                [.count: .int(writer.droppedChunks)]
            )
            throw CaptureInterrupted(url: url, reason: failure)
        }
        return url
    }

    public func cancel() async {
        let url = session?.outputURL
        await stop()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    private func stop() async {
        guard let current = session else { return }
        // removeTap runs first, while the engine's render cycle still serialises with it: a tap block in flight has yielded its buffer before finish() closes the stream, and the consumer drains it before the file is released.
        stopWatching()
        engine?.removeTap()
        engine?.stop()
        engine = nil
        endHandler = nil
        current.bufferContinuation.finish()
        await current.consumerTask.value
        session = nil
        outputScratch = nil
        levelMeter.reset()
    }
}

/// Counts the buffers a tap delivers, paused or not, so a watch can tell an input that stopped from one gone quiet.
final class TapPulse: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    func beat() {
        count.withLock { $0 &+= 1 }
    }

    var beats: Int { count.withLock { $0 } }
}

/// Unchecked Sendable: each box owns a freshly-copied PCM buffer, handed off once to a single consumer.
private final class BufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let capturedAt: ContinuousClock.Instant?
    init(buffer: AVAudioPCMBuffer, capturedAt: ContinuousClock.Instant?) {
        self.buffer = buffer
        self.capturedAt = capturedAt
    }
}

extension MicAudioSource {
    #if canImport(CoreAudio) && os(macOS)
    static func applyInputDevice(uid: String, to inputNode: AVAudioInputNode) throws {
        guard var deviceID = AudioDevices.deviceID(forUID: uid) else {
            return
        }
        guard let unit = inputNode.audioUnit else { return }
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            ParolaLog.error(.audioCapture, "could not set the input device", [.count: .int(Int(status))])
            throw MicrophoneUnavailable(.didNotStart)
        }
    }
    #else
    static func applyInputDevice(uid: String, to inputNode: AVAudioInputNode) throws {}
    #endif
}
