import AVFoundation

/// The converter a capture writes through: it mixes the channels to mono rather than keeping the first, so a source on one side is never lost.
enum CaptureConverter {
    static func make(from source: AVAudioFormat, to output: AVAudioFormat) -> AVAudioConverter? {
        let converter = AVAudioConverter(from: source, to: output)
        converter?.downmix = true
        return converter
    }
}

/// Converts one captured buffer of a live stream through a persistent `AVAudioConverter`.
///
/// The input block signals `.noDataNow` (never `.endOfStream`) once the chunk is handed over:
/// end-of-stream latches the converter permanently, so every later chunk of the recording
/// would convert to zero frames and be dropped.
enum StreamChunkConverter {
    /// Converts into `scratch`, growing it when a chunk needs more room; the returned buffer is the scratch itself.
    static func convert(
        chunk: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to outputFormat: AVAudioFormat,
        reusing scratch: inout AVAudioPCMBuffer?
    ) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / chunk.format.sampleRate
        let capacity = AVAudioFrameCount(Double(chunk.frameLength) * ratio + 1024)
        if (scratch?.frameCapacity ?? 0) < capacity || scratch?.format != outputFormat {
            scratch = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)
        }
        guard let outBuffer = scratch else { return nil }
        outBuffer.frameLength = 0

        // The input block is `@Sendable`, but `convert` runs it on this thread before returning.
        nonisolated(unsafe) let input = chunk
        nonisolated(unsafe) var consumed = false
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, outBuffer.frameLength > 0 else { return nil }
        return outBuffer
    }
}

extension AVAudioPCMBuffer {
    /// Leaves out the first `frames` of a mono float buffer.
    func dropFirst(_ frames: AVAudioFrameCount) {
        leaveOut(0..<Int(frames))
    }

    /// Takes `frames` out of a mono float buffer and closes the gap.
    func leaveOut(_ frames: Range<Int>) {
        let dropped = frames.clamped(to: 0..<Int(frameLength))
        guard let channel = floatChannelData?[0], !dropped.isEmpty else { return }
        memmove(channel + dropped.lowerBound, channel + dropped.upperBound, (Int(frameLength) - dropped.upperBound) * MemoryLayout<Float>.size)
        frameLength -= AVAudioFrameCount(dropped.count)
    }
}
