import AVFoundation
import os

/// Where a capture hands a copy of each chunk it wrote, and the reason its file stopped taking writes: one short lock, never an await.
final class CaptureTee: Sendable {
    private struct State {
        var consumer: (@Sendable ([Float]) -> Void)?
        var writeFailed: (@Sendable (String) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ consumer: (@Sendable ([Float]) -> Void)?) {
        state.withLock { $0.consumer = consumer }
    }

    func setWriteFailed(_ handler: (@Sendable (String) -> Void)?) {
        state.withLock { $0.writeFailed = handler }
    }

    func reportWriteFailed(_ reason: String) {
        state.withLock { $0.writeFailed }?(reason)
    }

    func forward(_ buffer: AVAudioPCMBuffer) {
        guard let consumer = state.withLock({ $0.consumer }),
              let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        consumer(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
    }
}

/// Writes a live capture's converted chunks to its file, latching the first write failure so a
/// take that stopped landing on disk is reported instead of read back as silence.
// Unchecked Sendable: `writeChunk` runs only under the `closed` lock and `closeFile` once after it is set; the latches are lock-guarded so a tap thread can report a drop.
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

    init(
        tee: CaptureTee = CaptureTee(),
        writeChunk: @escaping (AVAudioPCMBuffer) throws -> Void,
        closeFile: @escaping () -> Void = {}
    ) {
        self.writeChunk = writeChunk
        self.closeFile = closeFile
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

    /// Writes the header and lets the file go, even while an engine that never stopped still holds this writer; a write in flight on another thread lands first.
    func close() {
        let first = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        if first { closeFile() }
    }

    func write(_ buffer: AVAudioPCMBuffer, telling: Bool = true) {
        guard failure == nil, !isPaused else { return }
        // Held across the chunk so a close waits for it; a close holds it only to set the flag, never across its own I/O.
        let written: Result<Void, any Error>? = closed.withLockUnchecked { closed in
            guard !closed else { return nil }
            return Result { try writeChunk(buffer) }
        }
        guard let written else { return }
        do {
            try written.get()
            if telling { tee.forward(buffer) }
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
        writeSilence(frames: AVAudioFrameCount(max(0, duration.wallSeconds * format.sampleRate)), format: format)
    }

    /// `telling` false keeps the silence from whoever listens along, for time that is already over.
    func writeSilence(frames: AVAudioFrameCount, format: AVAudioFormat, telling: Bool = true) {
        var remaining = frames
        guard remaining > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: min(remaining, 16_384)) else { return }
        let channels = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for channel in channels { if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) } }
        while remaining > 0 {
            buffer.frameLength = min(remaining, buffer.frameCapacity)
            write(buffer, telling: telling)
            remaining -= buffer.frameLength
        }
    }

    func fail(_ reason: String) {
        let first = latchedFailure.withLock { latched in
            guard latched == nil else { return false }
            latched = reason
            return true
        }
        if first { tee.reportWriteFailed(reason) }
    }
}
