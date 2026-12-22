import Foundation
import AVFoundation

/// Provides audio to the transcription engine as a decoded file URL.
///
/// For files this is the original path; for live capture (mic, system audio)
/// it's a temporary WAV the source wrote to disk.
public protocol AudioSource: Sendable {
    /// Resolves the URL to a file ready for transcription. May start recording.
    func prepare() async throws -> URL

    /// Stops any in-flight capture. Safe to call multiple times.
    func cancel() async

    /// Best-effort duration in seconds. Returns nil for live sources or when probing fails.
    func estimatedDuration() async -> Double?
}

public extension AudioSource {
    func estimatedDuration() async -> Double? { nil }
}

enum AudioLevel {
    /// Maps a PCM buffer's RMS energy to a 0...1 amplitude (dB-normalised over a -55 dB floor).
    static func normalised(of buffer: AVAudioPCMBuffer) -> Float {
        level(ofChannel: 0, in: buffer)
    }

    /// The same for the loudest channel, so what plays only on the right doesn't read as silence.
    static func loudestChannel(of buffer: AVAudioPCMBuffer) -> Float {
        let channels = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        return (0..<channels).reduce(0) { max($0, level(ofChannel: $1, in: buffer)) }
    }

    private static func level(ofChannel channel: Int, in buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let samples = channels[channel]
        var sumSquares: Float = 0
        for index in 0..<frameCount {
            let sample = samples[index]
            sumSquares += sample * sample
        }
        return normalised(rms: sqrtf(sumSquares / Float(frameCount)))
    }

    /// Whether every sample of the buffer's first channel is exactly zero: digital silence, which a live input sends only when something cut it off.
    static func isAllZeros(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return false }
        return isAllZeros(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
    }

    static func isAllZeros(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        !samples.isEmpty && !samples.contains { $0 != 0 }
    }

    static func normalised(rms: Float) -> Float {
        let minDb: Float = -55
        let db = 20 * log10f(max(rms, 1e-7))
        let clamped = max(minDb, min(0, db))
        return (clamped - minDb) / -minDb
    }
}
