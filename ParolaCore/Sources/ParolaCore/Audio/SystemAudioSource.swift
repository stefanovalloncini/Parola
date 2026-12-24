#if os(macOS)
import Foundation
import AVFoundation
import ScreenCaptureKit

/// Captures system audio output via ScreenCaptureKit and writes 16 kHz mono Float32 WAV.
///
/// Requires the host process to have Screen Recording permission. The very first call
/// will trigger the standard TCC prompt.
/// A running ScreenCaptureKit stream, as the source holds it: something to stop.
protocol SystemAudioStream: Sendable {
    func stop() async
}

@available(macOS 13.0, *)
public actor SystemAudioSource: LiveAudioSource {
    typealias OpenStream = @Sendable (SampleHandler) async throws -> any SystemAudioStream

    /// How many times a stream ScreenCaptureKit stopped is brought back up before the end is told; one that then held for `steadyAfter` starts the count anew.
    static let rebuildLimit = 3
    private static let steadyAfter: Duration = .seconds(5 * 60)
    /// The wait before each try of one rebuild: while a screen is unplugged or a lid closes, there may be no display to open the stream on.
    static let reopenWaits: [Duration] = [.zero, .seconds(1), .seconds(3), .seconds(6)]

    private var stream: (any SystemAudioStream)?
    private var starting = false
    private var handler: SampleHandler?
    private let outputURL: URL?
    private let outputFormat: AVAudioFormat
    private let callbackQueue = DispatchQueue(label: "com.parola.system-audio")
    public nonisolated let levelMeter: LevelMeter
    private var captureFailure: String?
    /// Set once the capture is asked to end; a stream that stops after that has nothing to report.
    private var stopping = false
    private var endHandler: (@Sendable () -> Void)?
    private var endedByItself = false
    private var reopening: Task<Bool, Never>?
    private var rebuildsLeft = SystemAudioSource.rebuildLimit
    private var rebuiltAt: ContinuousClock.Instant?
    private let reopenWaits: [Duration]
    private let sink: (@Sendable ([Float]) -> Void)?
    private let tee = CaptureTee()
    private let openStream: OpenStream

    public init() {
        self.init(sink: nil)
    }

    /// Hands the converted samples to `sink` instead of writing a file; there is nothing to prepare or keep.
    public init(samples sink: @escaping @Sendable ([Float]) -> Void) {
        self.init(sink: sink)
    }

    init(
        samples sink: @escaping @Sendable ([Float]) -> Void, reopenWaits: [Duration] = SystemAudioSource.reopenWaits, openStream: @escaping OpenStream
    ) {
        self.init(sink: sink, reopenWaits: reopenWaits, openStream: openStream)
    }

    /// Writes its levels to `levelMeter`, so a source that chose this route hands out the meter it already gave.
    init(levelMeter: LevelMeter, samples sink: (@Sendable ([Float]) -> Void)?) {
        self.init(sink: sink, levelMeter: levelMeter)
    }

    private init(
        sink: (@Sendable ([Float]) -> Void)?, levelMeter: LevelMeter = LevelMeter(), reopenWaits: [Duration] = SystemAudioSource.reopenWaits,
        openStream: @escaping OpenStream = { try await SystemAudioSource.openDisplayStream(for: $0) }
    ) {
        self.sink = sink
        self.levelMeter = levelMeter
        self.reopenWaits = reopenWaits
        self.openStream = openStream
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
        guard stream == nil, !starting else { return }
        starting = true
        defer { starting = false }
        let handler = try makeHandler(writer: try makeWriter())
        let opened: any SystemAudioStream
        do {
            opened = try await openStream(handler)
        } catch {
            handler.writer.close()
            removeScratchFile()
            throw error
        }
        guard !stopping else {
            await opened.stop()
            await handler.drain()
            handler.writer.close()
            throw CancellationError()
        }
        self.stream = opened
        self.handler = handler
    }

    private func makeWriter() throws -> CaptureFileWriter {
        if let sink { return .forwarding(to: sink) }
        guard let outputURL else { throw ParolaError.captureUnavailable("no file to record to") }
        return CaptureFileWriter(file: try AVAudioFile(
            forWriting: outputURL,
            settings: outputFormat.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ), tee: tee)
    }

    /// A handler for one stream; one that replaces a stopped stream fills the gap since `gapStart` with silence.
    private func makeHandler(writer: CaptureFileWriter, gapStart: ContinuousClock.Instant? = nil) throws -> SampleHandler {
        guard let srcFormat = AVAudioFormat(standardFormatWithSampleRate: Self.captureRate, channels: 2),
              let converter = CaptureConverter.make(from: srcFormat, to: outputFormat) else {
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }
        return SampleHandler(
            converter: converter,
            writer: writer,
            outputFormat: outputFormat,
            queue: callbackQueue,
            gapStart: gapStart,
            onLevel: { [levelMeter] in levelMeter.record($0) },
            onEnd: { [weak self] error in Task { await self?.captureEnded(error) } }
        )
    }

    private static let captureRate = 48_000.0

    /// The stream on the main display: the one with the menu bar, which an unplugged external screen least often is.
    static func openDisplayStream(for handler: SampleHandler) async throws -> any SystemAudioStream {
        try LiveAudioSourceFactory.requireRealSystemAudio()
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
        let main = CGMainDisplayID()
        guard let id = captureDisplayID(among: content.displays.map { ($0.displayID, $0.displayID == main) }),
              let display = content.displays.first(where: { $0.displayID == id }) else {
            ParolaLog.error(.audioCapture, "no display available for system audio")
            throw ParolaError.captureUnavailable(FixedFailureText.systemAudioDidNotStart)
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(captureRate)
        config.channelCount = 2
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: handler)
        do {
            try stream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: handler.queue)
            try await stream.startCapture()
        } catch {
            ParolaLog.error(
                .audioCapture,
                "system audio capture failed to start, screen recording granted \(CGPreflightScreenCaptureAccess())",
                [.error: .error(error)]
            )
            try? await stream.stopCapture()
            if error is CancellationError { throw error }
            throw ParolaError.captureUnavailable(
                Self.startFailureReason(for: error, screenRecordingGranted: CGPreflightScreenCaptureAccess())
            )
        }
        return DisplayStream(stream: stream)
    }

    /// The main display when it is listed, else the first one.
    static func captureDisplayID(among displays: [(id: CGDirectDisplayID, isMain: Bool)]) -> CGDirectDisplayID? {
        (displays.first { $0.isMain } ?? displays.first)?.id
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

    public func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) async {
        tee.setWriteFailed(handler)
    }

    public func whenCaptureEnds(_ handler: @escaping @Sendable () -> Void) async {
        if endedByItself {
            handler()
        } else {
            endHandler = handler
        }
    }

    /// ScreenCaptureKit stopped the stream without being asked, after a display change or an error say. A new stream into the same
    /// file takes over; only one that can't be opened is told as the end.
    func captureEnded(_ error: any Error) async {
        guard !stopping, !endedByItself, reopening == nil else { return }
        ParolaLog.error(.audioCapture, "system audio capture stopped on its own", [.error: .error(error)])
        let attempt = Task { await reopen() }
        reopening = attempt
        let reopened = await attempt.value
        reopening = nil
        if reopened { return }
        guard !stopping, !endedByItself else { return }
        endedByItself = true
        endHandler?()
        endHandler = nil
    }

    private func reopen() async -> Bool {
        if let rebuiltAt, rebuiltAt.duration(to: .now) > Self.steadyAfter { rebuildsLeft = Self.rebuildLimit }
        guard rebuildsLeft > 0, let writer = handler?.writer else { return false }
        rebuildsLeft -= 1
        let gapStart = ContinuousClock.now
        for wait in reopenWaits {
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !stopping else { return true }
            let opened: any SystemAudioStream
            let fresh: SampleHandler
            do {
                fresh = try makeHandler(writer: writer, gapStart: gapStart)
                opened = try await openStream(fresh)
            } catch {
                ParolaLog.error(.audioCapture, "could not bring the system audio capture back", [.error: .error(error)])
                // Without the permission each try could put macOS's question up again.
                if case ParolaError.captureUnavailable(FixedFailureText.systemAudioNotAllowed) = error { return false }
                continue
            }
            guard !stopping else {
                await opened.stop()
                return true
            }
            stream = opened
            handler = fresh
            rebuiltAt = .now
            ParolaLog.notice(.audioCapture, "system audio capture came back on a new stream")
            return true
        }
        return false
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
        if let reopening {
            reopening.cancel()
            _ = await reopening.value
        }
        if let stream {
            await stream.stop()
            self.stream = nil
        }
        if let handler {
            await handler.drain()
            captureFailure = handler.failure
            handler.writer.close()
        }
        handler = nil
        levelMeter.reset()
    }
}

// Unchecked Sendable: the source only ever stops it, which ScreenCaptureKit takes from any thread.
private struct DisplayStream: SystemAudioStream, @unchecked Sendable {
    let stream: SCStream

    func stop() async {
        try? await stream.stopCapture()
    }
}

// Unchecked Sendable: state is set in init, then mutated only on the serial DispatchQueue
// passed in via `queue` (ScreenCaptureKit's sample-handler queue). `drain()` synchronises
// with that queue before the owning actor releases this handler.
@available(macOS 13.0, *)
final class SampleHandler: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private let converter: AVAudioConverter
    let writer: CaptureFileWriter
    private let outputFormat: AVAudioFormat
    let queue: DispatchQueue
    private var gapStart: ContinuousClock.Instant?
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
        gapStart: ContinuousClock.Instant? = nil,
        onLevel: @escaping @Sendable (Float) -> Void,
        onEnd: @escaping @Sendable (any Error) -> Void
    ) {
        self.converter = converter
        self.writer = writer
        self.outputFormat = outputFormat
        self.queue = queue
        self.gapStart = gapStart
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
        if writer.isPaused { gapStart = nil }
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
        if let gapStart {
            self.gapStart = nil
            let chunk = Duration.seconds(Double(outBuffer.frameLength) / outputFormat.sampleRate)
            writer.writeSilence(gapStart.duration(to: .now) - chunk, format: outputFormat)
        }
        writer.write(outBuffer)
        onLevel(AudioLevel.loudestChannel(of: copied))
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
