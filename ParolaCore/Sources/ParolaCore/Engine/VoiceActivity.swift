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
