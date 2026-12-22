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
    /// session's own recovery for damaged audio still runs.
    static func copy(of url: URL, into folder: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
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
            guard try written.get() > 0 else { throw ParolaError.audioLoadFailed(url, underlying: "the decoder returned no samples") }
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
    private static func write(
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
        let written = file.length
        if #available(macOS 15.0, iOS 18.0, *) { file.close() }
        return written
    }

    private static let notWritten = ParolaError.ioError(FixedFailureText.audioCopyNotWritten)

    /// A copy that can't be written is the disk's fault, whatever code Core Audio gives it, and never the file's.
    private static func onDisk<T>(_ write: () throws -> T) throws -> T {
        do { return try write() } catch { throw notWritten }
    }
}
