import AVFoundation
import Foundation

/// Scores stretches of a recording straight off disk, a few half-second slices per stretch, so
/// checking a handful of repeated segments never costs a decode of the whole file.
final class AudioFileEnergyProbe: SegmentEnergyProbe {
    private let file: AVAudioFile
    private let duration: Double
    private var windows: [Double]?

    /// `windowEnergies` is the engine's own measurement of the planner's windows, when it has one.
    init?(url: URL, windowEnergies: [Double]? = nil) {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0,
              file.length > 0 else {
            ParolaLog.notice(.engineWhisperKit, "no energy probe: the audio would not open")
            return nil
        }
        self.file = file
        duration = Double(file.length) / file.processingFormat.sampleRate
        // The engine's decode sums and rescales channels, so its loudness matches the file's only for mono.
        windows = file.processingFormat.channelCount == 1 ? windowEnergies.flatMap { $0.isEmpty ? nil : $0 } : nil
    }

    /// Measured over windows spread across the whole recording rather than over the segments in
    /// hand: a file whose only sound is the hallucination would otherwise take that as its
    /// reference and rule it loud.
    func windowEnergies() -> [Double] {
        if let windows { return windows }
        let measured = ProbeWindowPlanner.candidates(duration: duration)
            .compactMap { try? ProbeAudioExtractor.energy(of: $0, in: file) }
        windows = measured
        return measured
    }

    func energy(from start: Double, to end: Double) -> Double? {
        let start = max(0, start)
        let end = min(end, duration)
        guard end > start else { return nil }
        return try? ProbeAudioExtractor.energy(
            of: AudioProbeWindow(start: start, duration: end - start),
            in: file
        )
    }

    /// Two seconds of the room before the stretch give the voiced-run test its baseline.
    private static let leadInSeconds = 2.0
    private static let longestVoiceCheck = 12.0

    func hasVoice(from start: Double, to end: Double) -> Bool? {
        let end = min(end, duration, start + Self.longestVoiceCheck)
        let from = max(0, start - Self.leadInSeconds)
        guard end > start, let samples = samples(from: from, to: end) else { return nil }
        let scoring = min(samples.count, Int((start - from) * file.processingFormat.sampleRate))
        return VoiceActivity.hasVoicedRun(in: samples[...], sampleRate: Int(file.processingFormat.sampleRate), scoringFrom: scoring)
    }

    func voicedShare(from start: Double, to end: Double) -> Double? {
        guard let samples = samples(from: max(0, start), to: min(end, start + Self.longestVoiceCheck)) else { return nil }
        return PitchedVoice.mostVoicedShare(in: samples[...], sampleRate: file.processingFormat.sampleRate)
    }

    private func samples(from start: Double, to end: Double) -> [Float]? {
        let sampleRate = file.processingFormat.sampleRate
        let end = min(end, duration)
        guard end > start, sampleRate > 0,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount((end - start) * sampleRate) + 1
              ) else { return nil }
        file.framePosition = AVAudioFramePosition(start * sampleRate)
        guard (try? file.read(into: buffer, frameCount: buffer.frameCapacity)) != nil,
              let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
