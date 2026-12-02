import Foundation
@preconcurrency import WhisperKit

/// A short recording gives the language probe one stretch of audio, read once or as two overlapping halves, and over a few
/// seconds Whisper can lean to a language near the one spoken: a short Italian reply was read as Slovak, far-off voices as
/// Arabic, neither with any certainty. When the probe settles on a language the person doesn't speak without being sure
/// of it, its loudest window is decoded in each language they speak, and the one that writes words with the likeliest
/// tokens is assumed instead. When none writes a word, the probe's pick stands.
enum ShortClipLanguage {
    /// One greedy decode of the probe's loudest window in a language.
    typealias Decode = @Sendable (_ language: String) async throws -> [TranscriptionSegment]

    /// `isShort` is whether the probe's audio was too short to read two windows apart.
    static func checked(
        _ decided: LanguageDetection?,
        readings: [WhisperLanguageReading],
        isShort: Bool,
        speaks: Set<String>,
        decode: Decode
    ) async -> LanguageDetection? {
        guard let decided, isShort, !speaks.isEmpty, !speaks.contains(decided.code),
              !readings.contains(where: { $0.language == decided.code && $0.confidence >= WhisperLanguageVote.certainty })
        else { return decided }
        var best: (language: String, logprob: Float)?
        for language in speaks.sorted() {
            guard !Task.isCancelled else { return decided }
            guard let lines = try? await decode(language) else { continue }
            let said = lines.filter { !SpokenText.normalized($0.text).isEmpty && !WhisperChunks.isSignOff($0) }
            guard !said.isEmpty else { continue }
            let logprob = LanguageSwitches.likelihood(of: said)
            if best.map({ logprob > $0.logprob }) ?? true { best = (language, logprob) }
        }
        guard let best else { return decided }
        ParolaLog.info(
            .engineWhisperKit, "assumed a language the person speaks over an unsure probe",
            [.language: .safe(LanguageToken(best.language))]
        )
        return .assumed(best.language)
    }

    static func options(_ language: String) -> DecodingOptions {
        BlankFallbackRescue.greedy(
            WhisperKitTranscriber.decodingOptions(for: TranscriptionOptions(), pin: (language: language, detectLanguage: false))
        )
    }
}
