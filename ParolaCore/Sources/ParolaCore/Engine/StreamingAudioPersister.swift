import AVFoundation
import Foundation
import os

/// Appends streamed mono Float32 samples to a temporary WAV file as they arrive,
/// so a live recording never accumulates in memory.
final class StreamingAudioPersister: Sendable {
    private static let tapChunksPerMinuteAt48kHz = 1800
    private static let maxBufferedChunks = 3 * tapChunksPerMinuteAt48kHz

    let url: URL
    private let continuation: AsyncStream<[Float]>.Continuation
    private let writerTask: Task<URL?, Never>
    private let dropped = OSAllocatedUnfairLock(initialState: false)
    private let failed: OSAllocatedUnfairLock<Bool>
    private let failureHandler: OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>

    /// `failingAfter` is a test seam: writes past that many fail, the way a full disk would.
    init?(sampleRate: Double, filePrefix: String = "parola-recording", failingAfter writeLimit: Int? = nil) {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else { return nil }
        let url = RecordingScratch.fileURL(prefix: filePrefix)
        guard let file = try? AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ) else { return nil }

        self.url = url
        let (stream, continuation) = AsyncStream.makeStream(
            of: [Float].self,
            bufferingPolicy: .bufferingNewest(Self.maxBufferedChunks)
        )
        self.continuation = continuation
        let audioFile = file
        let failed = OSAllocatedUnfairLock(initialState: false)
        self.failed = failed
        let failureHandler = OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>(initialState: nil)
        self.failureHandler = failureHandler
        writerTask = Task.detached(priority: .utility) {
            var writes = 0
            var stopped = false
            for await samples in stream {
                guard !stopped, !samples.isEmpty else { continue }
                let allowed = writeLimit.map { writes < $0 } ?? true
                let failure = allowed ? Self.append(samples, to: audioFile, format: format) : FixedFailureText.recordingNotWritten
                if let failure {
                    stopped = true
                    failed.withLock { $0 = true }
                    failureHandler.withLock { $0 }?(failure)
                } else {
                    writes += 1
                }
            }
            // A failed write keeps everything before it; only a file with nothing in it goes.
            guard writes > 0 else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return url
        }
    }

    /// True when the writer fell behind: the take has gaps but everything else is still on disk.
    var droppedAudio: Bool {
        dropped.withLock { $0 }
    }

    /// True when a write failed: the file ends where the failure began.
    var writeFailed: Bool {
        failed.withLock { $0 }
    }

    /// Calls `handler` once, with the reason, when a write fails; the writes before it stay in the file.
    func whenWriteFails(_ handler: @escaping @Sendable (String) -> Void) {
        failureHandler.withLock { $0 = handler }
    }

    func append(_ samples: [Float]) {
        if case .dropped = continuation.yield(samples) {
            noteDrop()
        }
    }

    func noteDrop() {
        dropped.withLock { $0 = true }
    }

    /// Finishes the WAV and returns its URL, or nil if nothing was written.
    func finish() async -> URL? {
        continuation.finish()
        return await writerTask.value
    }

    /// Finishes and deletes the file; for teardown paths that won't use the recording.
    func discard() async {
        if let url = await finish() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Nil once the chunk is on disk; otherwise why it isn't.
    private static func append(_ samples: [Float], to file: AVAudioFile, format: AVAudioFormat) -> String? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return FixedFailureText.recordingNotWritten
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        do {
            try file.write(from: buffer)
            return nil
        } catch {
            ParolaLog.error(.streaming, "live take write failed", [.error: .error(error)])
            return ModelDownloadFailure.isDiskFull(error) ? FixedFailureText.recordingDiskFull : FixedFailureText.recordingNotWritten
        }
    }
}
