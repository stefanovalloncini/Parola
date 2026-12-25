import AVFoundation
import Foundation
@preconcurrency import WhisperKit

/// When the live loop counts audio as voice: each buffer is read against the quietest of the `baselineBuffers` before it.
enum VoiceActivity {
    /// Not WhisperKit's 0.3: over a −65 dB room, clean speech peaking at −38 dBFS reads 0.21–0.26 and room tone stays under 0.13.
    static let silenceThreshold: Float = 0.2
    /// A stop click fills one buffer; a word runs longer.
    static let minimumRunSeconds: Float = 0.2
    static let baselineBuffers = 20

    /// The loop's stop rule over audio already in hand, cut into the 100 ms buffers a microphone delivers.
    /// Buffers before `scoringFrom` only set the baseline; a run counts from there on.
    static func hasVoicedRun(in samples: ArraySlice<Float>, sampleRate: Int, scoringFrom: Int? = nil) -> Bool {
        let scoringFrom = scoringFrom ?? samples.startIndex
        let length = max(1, sampleRate / 10)
        let needed = Int(minimumRunSeconds * Float(sampleRate))
        var averages: [Float] = []
        var run = 0
        for start in stride(from: samples.startIndex, to: samples.endIndex, by: length) {
            let buffer = Array(samples[start..<min(samples.endIndex, start + length)])
            if let baseline = averages.suffix(baselineBuffers).min(),
               start >= scoringFrom,
               AudioProcessor.calculateRelativeEnergy(of: buffer, relativeTo: baseline) > silenceThreshold {
                run += buffer.count
                if run >= needed { return true }
            } else {
                run = 0
            }
            averages.append(AudioProcessor.calculateAverageEnergy(of: buffer))
        }
        return false
    }
}

/// Tells a recording with nothing in it from one with words. A speech model answers silence with a sentence of its own.
public enum SilentRecording {
    /// Whether `url` holds no voice and is never louder than a silent room. False when it can't be read.
    public static func isSilent(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return false }
        let format = file.processingFormat, rate = Int(format.sampleRate)
        guard rate > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 30)) else { return false }
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let channels = buffer.floatChannelData else { return false }
            for channel in 0..<Int(format.channelCount) {
                let samples = Array(UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength)))
                if reachesFloor(samples, rate: rate) || VoiceActivity.hasVoicedRun(in: samples[...], sampleRate: rate) { return false }
            }
        }
        return true
    }

    private static func reachesFloor(_ samples: [Float], rate: Int) -> Bool {
        let length = max(1, rate / 10)
        return stride(from: 0, to: samples.count, by: length).contains { start in
            let part = samples[start..<min(samples.count, start + length)]
            let meanSquare = part.reduce(0) { $0 + $1 * $1 } / Float(part.count)
            return AudioLevel.normalised(rms: meanSquare.squareRoot()) >= LevelMeter.soundFloor
        }
    }
}
