import AVFoundation
import Foundation
import os
@preconcurrency import WhisperKit

/// The audio a helper engine reads: 16 kHz mono, decoded by the app into a folder of its own. macOS lets the app read a
/// file the person picked in a folder it guards, and not the helper, so the helper never opens the person's file.
/// Whisper's own loader makes it, so Whisper in the helper reads the samples it would have read in the app.
enum HelperAudio {
    static let sampleRate = Double(WhisperKit.sampleRate)
    /// Seconds decoded at a time, as Whisper's loader takes them.
    static let sliceSeconds = 600.0
    /// Room the copy leaves on the disk beyond its own size.
    static let spareDiskBytes = 100_000_000.0

    /// Writes the copy into `folder` and returns it. A file that doesn't decode fails as an engine's read would, so the
    /// session's own recovery for damaged audio still runs. One that ends early without failing is noted in `lost`: the copy is
    /// whole to the engine that reads it.
    static func copy(
        of url: URL, into folder: URL, lost: LostAudio? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let output = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        let header = await BoundedFileRead.run(deadline: FileReadDeadline.header) { FileAudioSource(url: url).synchronousDuration() }
        let duration: Double? = if case .done(let seconds) = header { seconds } else { nil }
        let stop = OSAllocatedUnfairLock(initialState: false)
        let read = await withTaskCancellationHandler {
            await BoundedFileRead.run(deadline: FileReadDeadline.forDecoding(url, durationSeconds: duration)) {
                Result { try write(url, to: output, folder: folder, isCancelled: { stop.withLock { $0 } }, progress: progress) }
            }
        } onCancel: {
            stop.withLock { $0 = true }
        }
        guard case .done(let written) = read else {
            stop.withLock { $0 = true }
            discard(output)
            try Task.checkCancellation()
            throw ParolaError.fileReadTimedOut(name: url.lastPathComponent)
        }
        do {
            try Task.checkCancellation()
            let frames = try written.get()
            guard frames > 0 else { throw ParolaError.audioLoadFailed(url, underlying: "the decoder returned no samples") }
            lost?.noteShortRead(Double(frames) / sampleRate, of: duration)
        } catch {
            discard(output)
            if isCancellation(error) || error is ParolaError { throw error }
            throw ParolaError.audioLoadFailed(url, underlying: String(describing: error))
        }
        return output
    }

    static func discard(_ copy: URL) {
        try? FileManager.default.removeItem(at: copy)
    }

    /// Frames written.
    static func write(
        _ url: URL, to output: URL, folder: URL, isCancelled: () -> Bool, progress: (@Sendable (Double) -> Void)?
    ) throws -> AVAudioFramePosition {
        try onDisk { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = input.fileFormat.sampleRate
        guard rate > 0, rate.isFinite else { return 0 }
        let duration = Double(input.length) / rate
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            return 0
        }
        let needed = duration * sampleRate * Double(MemoryLayout<Float>.size) + spareDiskBytes
        if let space = DiskSpace.reading(folder), Double(space.freeBytes) < needed { throw notWritten }
        let file = try onDisk {
            try AVAudioFile(forWriting: output, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        if rate == sampleRate, input.fileFormat.channelCount == 1 {
            try copyUntilEnd(input, to: file, isCancelled: isCancelled, progress: progress)
        } else {
            var time = 0.0
            while time < duration {
                if isCancelled() { throw CancellationError() }
                let end = min(time + sliceSeconds, duration)
                try autoreleasepool {
                    let buffer = try AudioProcessor.loadAudio(fromFile: input, startTime: time, endTime: end)
                    try onDisk { try file.write(from: buffer) }
                }
                time = end
                progress?(min(1, time / duration))
            }
        }
        let written = file.length
        if #available(macOS 15.0, iOS 18.0, *) { file.close() }
        return written
    }

    /// For a file already at Whisper's rate: a read can come back short, so it reads on until the file ends. A compressed
    /// file's length is an estimate, so a read that throws in its last second has met the end.
    private static func copyUntilEnd(
        _ input: AVAudioFile, to file: AVAudioFile, isCancelled: () -> Bool, progress: (@Sendable (Double) -> Void)?
    ) throws {
        let length = input.length
        while input.framePosition < length {
            if isCancelled() { throw CancellationError() }
            let position = input.framePosition
            let wanted = AVAudioFrameCount(min(Int64(sliceSeconds * sampleRate), length - position))
            let read = try autoreleasepool { () -> AVAudioFrameCount in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: wanted) else {
                    throw WhisperError.loadAudioFailed("Unable to create audio buffer")
                }
                do {
                    try input.read(into: buffer, frameCount: wanted)
                } catch {
                    guard position > 0, Double(length - position) < sampleRate else { throw error }
                    return 0
                }
                if buffer.frameLength > 0 { try onDisk { try file.write(from: buffer) } }
                return buffer.frameLength
            }
            guard read > 0 else { break }
            progress?(min(1, Double(input.framePosition) / Double(length)))
        }
    }

    private static let notWritten = ParolaError.ioError(FixedFailureText.audioCopyNotWritten)

    /// A copy that can't be written is the disk's fault, whatever code Core Audio gives it, and never the file's.
    private static func onDisk<T>(_ write: () throws -> T) throws -> T {
        do { return try write() } catch { throw notWritten }
    }
}
