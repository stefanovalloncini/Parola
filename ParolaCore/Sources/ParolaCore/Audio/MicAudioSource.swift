import Foundation
import AVFoundation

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
        self.init(deviceUID: deviceUID, filePrefix: filePrefix, fileURL: fileURL, sink: nil, captureMute: captureMute, hardware: .live)
    }

    /// Hands the converted samples to `sink` instead of writing a file, as a live take's or a caption's microphone does; there is nothing to prepare or keep.
    public init(deviceUID: String? = nil, samples sink: @escaping @Sendable ([Float]) -> Void, captureMute: CaptureMute? = nil) {
        self.init(deviceUID: deviceUID, filePrefix: "", fileURL: nil, sink: sink, captureMute: captureMute, hardware: .live)
    }

    init(
        deviceUID: String?, filePrefix: String, fileURL: URL?, sink: (@Sendable ([Float]) -> Void)?, captureMute: CaptureMute?,
        hardware: MicHardware
    ) {
        self.preferredDeviceUID = deviceUID
        self.filePrefix = filePrefix
        self.fileURL = fileURL
        self.sink = sink
        self.captureMute = captureMute
        self.hardware = hardware
    }

    public func inFlightURL() async -> URL? { session?.outputURL }

    public func setPaused(_ paused: Bool) async {
        session?.writer.setPaused(paused)
        guard !paused else { return }
        session?.converter.reset()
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
    }

    /// Brings the engine back after the system stopped it, on whatever input is there now; the session's file, writer, stream and consumer stay.
    public func restartCapture() async throws {
        guard let current = session else { return }
        engine?.removeTap()
        engine?.stop()
        let converter = try startEngine(writing: current.writer, into: current.bufferContinuation, converting: current.outputFormat)
        session?.converter = converter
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

        fresh.installTap(bufferSize: 4096, format: tapFormat) { buffer, time in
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
        return converter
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
        guard box.buffer.format == current.converter.inputFormat else { return }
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
        engine?.removeTap()
        engine?.stop()
        engine = nil
        current.bufferContinuation.finish()
        await current.consumerTask.value
        session = nil
        outputScratch = nil
        levelMeter.reset()
    }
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
