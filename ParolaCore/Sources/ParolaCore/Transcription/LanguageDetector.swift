import Foundation
@preconcurrency import WhisperKit

extension LanguageSwitches {
    /// What `WhisperKit.detectLangauge` hears, with the runners-up it drops, over a session's own decoder so a live take
    /// never touches the cached kit's.
    static func detector(
        featureExtractor: any FeatureExtracting,
        encoder: any AudioEncoding,
        decoder: any TextDecoding
    ) -> Detect {
        // The kit's parts are only read by sessions (see `SharedWhisperKit`), and a session's detects, decodes and checks run one after another.
        nonisolated(unsafe) let featureExtractor = featureExtractor
        nonisolated(unsafe) let encoder = encoder
        let hearer = GreedyLanguageDecoder(wrapping: decoder)
        return { samples in
            let length = featureExtractor.windowSamples ?? Constants.defaultWindowSamples
            guard let audio = AudioProcessor.padOrTrimAudio(fromArray: samples, startAt: 0, toLength: length),
                  let mel = try await featureExtractor.logMelSpectrogram(fromAudio: audio),
                  let encoded = try await encoder.encodeFeatures(mel) else { return [:] }
            return try await hearer.languages(of: encoded)
        }
    }
}
