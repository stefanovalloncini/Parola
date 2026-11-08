#if os(macOS)
import Foundation
import AVFoundation
import ScreenCaptureKit

/// Captures system audio output via ScreenCaptureKit and writes 16 kHz mono Float32 WAV.
///
/// Requires the host process to have Screen Recording permission. The very first call
/// will trigger the standard TCC prompt.
@available(macOS 13.0, *)
public actor SystemAudioSource: LiveAudioSource {
    private var stream: SCStream?
    private var handler: SampleHandler?
    private let outputURL: URL?
    private let outputFormat: AVAudioFormat
    private let callbackQueue = DispatchQueue(label: "com.parola.system-audio")
    public nonisolated let levelMeter = LevelMeter()
    private var captureFailure: String?
    /// Set once the capture is asked to end; a stream that stops after that has nothing to report.
    private var stopping = false
    private var endHandler: (@Sendable () -> Void)?
    private var endedByItself = false
    private let sink: (@Sendable ([Float]) -> Void)?
    private let tee = CaptureTee()

    public init() {
        self.init(sink: nil)
    }

    /// Hands the converted samples to `sink` instead of writing a file; there is nothing to prepare or keep.
    public init(samples sink: @escaping @Sendable ([Float]) -> Void) {
        self.init(sink: sink)
    }

    private init(sink: (@Sendable ([Float]) -> Void)?) {
        self.sink = sink
        self.outputURL = sink == nil ? RecordingScratch.fileURL(prefix: "parola-system") : nil
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            fatalError("unreachable: failed to build target audio format")
        }
        self.outputFormat = format
    }

    public func start() async throws {
        guard stream == nil else { return }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
        } catch {
            ParolaLog.error(
                .audioCapture, "screencapturekit unavailable, screen recording granted \(CGPreflightScreenCaptureAccess())",
                [.error: .error(error)]
            )
            throw ParolaError.captureUnavailable(
                Self.startFailureReason(for: error, screenRecordingGranted: CGPreflightScreenCaptureAccess())
            )
        }
        guard let display = content.displays.first else {
            ParolaLog.error(.audioCapture, "no display available for system audio")
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        guard let srcFormat = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ) else {
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }
        guard let converter = AVAudioConverter(from: srcFormat, to: outputFormat) else {
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }
        let writer: CaptureFileWriter
        if let sink {
            writer = .forwarding(to: sink)
        } else if let outputURL {
            writer = CaptureFileWriter(file: try AVAudioFile(
                forWriting: outputURL,
                settings: outputFormat.settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            ), tee: tee)
        } else {
            throw ParolaError.captureUnavailable("no file to record to")
        }

        let handler = SampleHandler(
            converter: converter,
            writer: writer,
            outputFormat: outputFormat,
            queue: callbackQueue,
            onLevel: { [levelMeter] in levelMeter.record($0) },
            onEnd: { [weak self] error in Task { await self?.captureEnded(error) } }
        )
        let stream = SCStream(filter: filter, configuration: config, delegate: handler)
        do {
            try stream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: callbackQueue)
            try await stream.startCapture()
        } catch {
            ParolaLog.error(
                .audioCapture,
                "system audio capture failed to start, screen recording granted \(CGPreflightScreenCaptureAccess())",
                [.error: .error(error)]
            )
            try? await stream.stopCapture()
            removeScratchFile()
            if error is CancellationError { throw error }
            throw ParolaError.captureUnavailable(
                Self.startFailureReason(for: error, screenRecordingGranted: CGPreflightScreenCaptureAccess())
            )
        }
        guard !stopping else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        self.stream = stream
        self.handler = handler
    }

    /// A refusal, or any failure while Screen Recording reads as off, asks for the permission; with it on, a refusal is a grant
    /// macOS no longer honours, which the same sentence covers. Anything else is a start that didn't come up.
    static func startFailureReason(for error: any Error, screenRecordingGranted: Bool) -> String {
        let declined = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.Code.userDeclined.rawValue
        return declined || !screenRecordingGranted ? FixedFailureText.systemAudioNotAllowed : FixedFailureText.systemAudioDidNotStart
    }

    public func prepare() async throws -> URL {
        try await stop()
        guard let outputURL else { throw ParolaError.captureUnavailable("a sample capture keeps no file") }
        if let captureFailure {
            ParolaLog.error(.audioRecording, "system audio take cut short by a write failure")
            throw CaptureInterrupted(url: outputURL, reason: captureFailure)
        }
        return outputURL
    }

    public func inFlightURL() async -> URL? { outputURL }

    public func setPaused(_ paused: Bool) async {
        handler?.setPaused(paused)
    }

    public func setTee(_ tee: (@Sendable ([Float]) -> Void)?) async {
        self.tee.set(tee)
    }

    public func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        if endedByItself {
            handler()
        } else {
            endHandler = handler
        }
    }

    /// ScreenCaptureKit stopped the stream without being asked, after a display change or an error say.
    func captureEnded(_ error: any Error) {
        guard !stopping, !endedByItself else { return }
        ParolaLog.error(.audioCapture, "system audio capture stopped on its own", [.error: .error(error)])
        endedByItself = true
        endHandler?()
        endHandler = nil
    }

    public func cancel() async {
        try? await stop()
        removeScratchFile()
    }

    private func removeScratchFile() {
        guard let outputURL else { return }
        try? FileManager.default.removeItem(at: outputURL)
    }

    private func stop() async throws {
        stopping = true
        endHandler = nil
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
        if let handler {
            await handler.drain()
            captureFailure = handler.failure
        }
        handler = nil
        levelMeter.reset()
    }
}

// Unchecked Sendable: state is set in init, then mutated only on the serial DispatchQueue
// passed in via `queue` (ScreenCaptureKit's sample-handler queue). `drain()` synchronises
// with that queue before the owning actor releases this handler.
@available(macOS 13.0, *)
private final class SampleHandler: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private let converter: AVAudioConverter
    private let writer: CaptureFileWriter
    private let outputFormat: AVAudioFormat
    private let queue: DispatchQueue
    private let onLevel: @Sendable (Float) -> Void
    private let onEnd: @Sendable (any Error) -> Void
    private var sampleScratch: AVAudioPCMBuffer?
    private var outputScratch: AVAudioPCMBuffer?
    private var sourceFormats = SourceFormatCache()

    var failure: String? { writer.failure }

    init(
        converter: AVAudioConverter,
        writer: CaptureFileWriter,
        outputFormat: AVAudioFormat,
        queue: DispatchQueue,
        onLevel: @escaping @Sendable (Float) -> Void,
        onEnd: @escaping @Sendable (any Error) -> Void
    ) {
        self.converter = converter
        self.writer = writer
        self.outputFormat = outputFormat
        self.queue = queue
        self.onLevel = onLevel
        self.onEnd = onEnd
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onEnd(error)
    }

    func setPaused(_ paused: Bool) {
        writer.setPaused(paused)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio,
              !writer.isPaused,
              sampleBuffer.isValid,
              let formatDesc = sampleBuffer.formatDescription,
              let asbd = formatDesc.audioStreamBasicDescription else {
            return
        }
        guard let srcFormat = sourceFormats.format(for: asbd) else { return }

        let frameCount = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let copied = SystemAudioSampleCopy.copy(
            sampleBuffer: sampleBuffer,
            srcFormat: srcFormat,
            frameCount: frameCount,
            reusing: &sampleScratch
        ) else {
            return
        }

        guard let outBuffer = StreamChunkConverter.convert(
            chunk: copied,
            with: converter,
            to: outputFormat,
            reusing: &outputScratch
        ) else { return }
        writer.write(outBuffer)
        onLevel(AudioLevel.normalised(of: copied))
    }

    func drain() async {
        await queue.drain()
    }
}

/// Copies samples out of a capture callback's sample buffer into a fresh PCM buffer. The
/// original `CMBlockBuffer` may be returned to ScreenCaptureKit's pool the moment the
/// callback returns — copying decouples our buffer's lifetime from theirs.
@available(macOS 13.0, *)
enum SystemAudioSampleCopy {
    /// Copies into `scratch`, growing it when a callback delivers more frames; the returned buffer is the scratch itself.
    static func copy(
        sampleBuffer: CMSampleBuffer,
        srcFormat: AVAudioFormat,
        frameCount: AVAudioFrameCount,
        reusing scratch: inout AVAudioPCMBuffer?
    ) -> AVAudioPCMBuffer? {
        if (scratch?.frameCapacity ?? 0) < frameCount || scratch?.format != srcFormat {
            scratch = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount)
        }
        guard let copy = scratch else { return nil }
        copy.frameLength = frameCount
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: copy.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return copy
    }
}


/// The capture's format almost never changes, so each buffer's description is compared before a new `AVAudioFormat` is made.
struct SourceFormatCache {
    private var current: (description: AudioStreamBasicDescription, format: AVAudioFormat)?

    init() {}

    /// Starts from a format already in use, so the description it was made from hands back that very instance.
    init(seeded format: AVAudioFormat, madeFrom description: AudioStreamBasicDescription) {
        current = (description, format)
    }

    mutating func format(for description: AudioStreamBasicDescription) -> AVAudioFormat? {
        if let current, sameDescription(current.description, description) { return current.format }
        var copy = description
        guard let format = AVAudioFormat(streamDescription: &copy) else { return nil }
        current = (description, format)
        return format
    }
}

private func sameDescription(_ lhs: AudioStreamBasicDescription, _ rhs: AudioStreamBasicDescription) -> Bool {
    lhs.mSampleRate == rhs.mSampleRate && lhs.mFormatID == rhs.mFormatID && lhs.mFormatFlags == rhs.mFormatFlags
        && lhs.mBytesPerPacket == rhs.mBytesPerPacket && lhs.mFramesPerPacket == rhs.mFramesPerPacket
        && lhs.mBytesPerFrame == rhs.mBytesPerFrame && lhs.mChannelsPerFrame == rhs.mChannelsPerFrame
        && lhs.mBitsPerChannel == rhs.mBitsPerChannel
}

#endif
