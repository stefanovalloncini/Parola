import AVFoundation
import os

/// Where a capture hands a copy of each chunk it wrote: one short lock and one array copy, never an await.
final class CaptureTee: Sendable {
    private struct State {
        var consumer: (@Sendable ([Float]) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ consumer: (@Sendable ([Float]) -> Void)?) {
        state.withLock { $0.consumer = consumer }
    }

    func forward(_ buffer: AVAudioPCMBuffer) {
        guard let consumer = state.withLock({ $0.consumer }),
              let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        consumer(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
    }
}

/// Writes a live capture's converted chunks to its file, latching the first write failure so a
/// take that stopped landing on disk is reported instead of read back as silence.
// Unchecked Sendable: `writeChunk` runs only on the capture's own serialized callback path; the latches are lock-guarded so a tap thread can report a drop.
final class CaptureFileWriter: @unchecked Sendable {
    private let writeChunk: (AVAudioPCMBuffer) throws -> Void
    private let closeFile: () -> Void
    private let closed = OSAllocatedUnfairLock(initialState: false)
    private let latchedFailure = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let drops = OSAllocatedUnfairLock<Int>(initialState: 0)
    private let paused = OSAllocatedUnfairLock(initialState: false)
    private let tee: CaptureTee

    init(file: AVAudioFile, tee: CaptureTee = CaptureTee()) {
        self.writeChunk = { [file] buffer in try file.write(from: buffer) }
        self.closeFile = { [file] in
            if #available(macOS 15.0, iOS 18.0, *) { file.close() }
        }
        self.tee = tee
    }

    init(tee: CaptureTee = CaptureTee(), writeChunk: @escaping (AVAudioPCMBuffer) throws -> Void) {
        self.writeChunk = writeChunk
        self.closeFile = {}
        self.tee = tee
    }

    func setTee(_ consumer: (@Sendable ([Float]) -> Void)?) {
        tee.set(consumer)
    }

    /// A writer with no file: each chunk's samples go to `sink`, copied before the capture reuses the buffer.
    static func forwarding(to sink: @escaping @Sendable ([Float]) -> Void) -> CaptureFileWriter {
        CaptureFileWriter { buffer in
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            sink(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
        }
    }

    var failure: String? {
        latchedFailure.withLock { $0 }
    }

    var droppedChunks: Int {
        drops.withLock { $0 }
    }

    var isPaused: Bool {
        paused.withLock { $0 }
    }

    func setPaused(_ value: Bool) {
        paused.withLock { $0 = value }
    }

    /// A backlog drop leaves a gap in the take but keeps everything already on disk, so it never fails the recording.
    func noteDrop() {
        drops.withLock { $0 += 1 }
    }

    /// Writes the header and lets the file go, even while an engine that never stopped still holds this writer.
    func close() {
        let first = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        if first { closeFile() }
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard failure == nil, !isPaused, !closed.withLock({ $0 }) else { return }
        do {
            try writeChunk(buffer)
            tee.forward(buffer)
        } catch {
            ParolaLog.error(
                .audioRecording,
                "capture write failed, take latched",
                [.error: .error(error), .count: .int(droppedChunks)]
            )
            fail(ModelDownloadFailure.isDiskFull(error) ? FixedFailureText.recordingDiskFull : FixedFailureText.recordingNotWritten)
        }
    }

    /// Fills a stretch the capture had no audio for, so what follows lands at its own time in the file.
    func writeSilence(_ duration: Duration, format: AVAudioFormat) {
        var remaining = AVAudioFrameCount(max(0, duration.wallSeconds * format.sampleRate))
        guard remaining > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: min(remaining, 16_384)) else { return }
        let channels = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for channel in channels { if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) } }
        while remaining > 0 {
            buffer.frameLength = min(remaining, buffer.frameCapacity)
            write(buffer)
            remaining -= buffer.frameLength
        }
    }

    func fail(_ reason: String) {
        latchedFailure.withLock { if $0 == nil { $0 = reason } }
    }
}
