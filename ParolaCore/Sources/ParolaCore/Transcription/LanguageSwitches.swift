import Foundation
import NaturalLanguage
@preconcurrency import WhisperKit

/// One probe pins a whole file to one language, and Whisper handed the wrong language token translates into it, or
/// writes the other language without case or punctuation. Lines that read as another language are the cheap evidence;
/// when their audio agrees, every line is heard for its language and the stretches in another one are decoded again in it.
enum LanguageSwitches {
    /// Language probabilities of a stretch of audio, keyed by Whisper's language code.
    typealias Detect = @Sendable ([Float]) async throws -> [String: Double]
    typealias Decode = BlankFallbackRescue.Decode

    /// Shorter text reads as anything to the recognizer.
    static let minimumGuessLetters = 24
    static let minimumGuessWords = 4
    static let textCertainty = 0.9
    /// Language ID on less audio than this is a coin toss.
    static let minimumDetectSeconds = 1.0
    static let audioCertainty = 0.5
    /// How far a stretch decoded again reaches into the pause either side of it.
    static let pauseReach = 1.0
    /// One decode window, so a stretch decoded again keeps its own context.
    static let longestStretch = 28.0

    static func redecoded(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        let readAs = segments.map { textLanguage(of: $0.text) }
        let others = Set(readAs.compactMap { $0 }).subtracting([pinned])
        guard !others.isEmpty else { return segments }
        let candidates = others.union([pinned])

        var heard: [String?] = Array(repeating: nil, count: segments.count)
        for index in segments.indices where readAs[index].map(others.contains) == true {
            heard[index] = try await language(of: segments[index], in: samples, among: candidates, sampleRate: sampleRate, detect: detect)
        }
        guard heard.contains(where: { $0.map(others.contains) == true }) else {
            ParolaLog.debug(
                .engineWhisperKit, "lines read as another language over audio in the pinned one",
                [.count: .int(heard.count(where: { $0 != nil }))]
            )
            return segments
        }
        for index in segments.indices where heard[index] == nil {
            heard[index] = try await language(of: segments[index], in: samples, among: candidates, sampleRate: sampleRate, detect: detect)
        }

        var out: [TranscriptionSegment] = []
        for stretch in stretches(of: segments, heard: filled(heard, default: pinned)) {
            let lines = Array(segments[stretch.range])
            guard stretch.language != pinned,
                  let span = span(of: stretch.range, in: segments, sampleCount: samples.count, sampleRate: sampleRate) else {
                out += lines
                continue
            }
            var spoken = options
            spoken.language = stretch.language
            spoken.detectLanguage = false
            spoken.clipTimestamps = []
            spoken.chunkingStrategy = nil
            let again: [TranscriptionSegment]
            do {
                again = try await decode(Array(samples[span]), spoken)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                ParolaLog.error(.engineWhisperKit, "decoding a stretch in its own language failed", [.error: .error(error)])
                out += lines
                continue
            }
            guard again.contains(where: { !SpokenText.normalized($0.text).isEmpty }) else {
                out += lines
                continue
            }
            out += again.map { BlankFallbackRescue.shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate) }
        }
        ParolaLog.info(.engineWhisperKit, "decoded the stretches in another language again", [.count: .int(others.count)])
        return out
    }

    /// The language a line's text is written in, when it is long enough to tell.
    static func textLanguage(of text: String) -> String? {
        let letters = text.filter(\.isLetter).count
        guard letters >= minimumGuessLetters,
              text.split(whereSeparator: \.isWhitespace).count >= minimumGuessWords else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
              probability >= textCertainty else { return nil }
        return String(language.rawValue.prefix(2))
    }

    private static func language(
        of segment: TranscriptionSegment,
        in samples: [Float],
        among candidates: Set<String>,
        sampleRate: Int,
        detect: Detect
    ) async throws -> String? {
        guard Double(segment.end - segment.start) >= minimumDetectSeconds,
              !SpokenText.normalized(segment.text).isEmpty,
              let span = span(of: [segment], sampleCount: samples.count, sampleRate: sampleRate) else { return nil }
        let probabilities: [String: Double]
        do {
            probabilities = try await detect(Array(samples[span]))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            return nil
        }
        guard let best = candidates.max(by: { (probabilities[$0] ?? 0, $1) < (probabilities[$1] ?? 0, $0) }),
              (probabilities[best] ?? 0) >= audioCertainty else { return nil }
        return best
    }

    /// A line too short to hear takes the language of the line before it, or after it at the start.
    private static func filled(_ heard: [String?], default pinned: String) -> [String] {
        var out: [String] = []
        for language in heard {
            out.append(language ?? out.last ?? "")
        }
        let first = heard.compactMap { $0 }.first ?? pinned
        return out.map { $0.isEmpty ? first : $0 }
    }

    private struct Stretch {
        var range: Range<Int>
        var language: String
    }

    private static func stretches(of segments: [TranscriptionSegment], heard: [String]) -> [Stretch] {
        var out: [Stretch] = []
        for index in segments.indices {
            if var last = out.last, last.language == heard[index],
               Double(segments[index].end - segments[last.range.lowerBound].start) <= longestStretch {
                last.range = last.range.lowerBound..<index + 1
                out[out.count - 1] = last
            } else {
                out.append(Stretch(range: index..<index + 1, language: heard[index]))
            }
        }
        return out
    }

    private static func span(of lines: [TranscriptionSegment], sampleCount: Int, sampleRate: Int) -> Range<Int>? {
        guard let first = lines.first, let last = lines.last else { return nil }
        return samples(from: Double(first.start), to: Double(last.end), sampleCount: sampleCount, sampleRate: sampleRate)
    }

    /// A stretch's lines, reaching halfway into the pause either side: a translated line's times can stop short of the speech.
    private static func span(of range: Range<Int>, in segments: [TranscriptionSegment], sampleCount: Int, sampleRate: Int) -> Range<Int>? {
        let start = Double(segments[range.lowerBound].start)
        let end = Double(segments[range.upperBound - 1].end)
        let before = range.lowerBound > 0 ? Double(segments[range.lowerBound - 1].end) : -Double.infinity
        let after = range.upperBound < segments.count ? Double(segments[range.upperBound].start) : Double.infinity
        return samples(
            from: before < start ? max(start - pauseReach, (before + start) / 2) : start,
            to: after > end ? min(end + pauseReach, (end + after) / 2) : end,
            sampleCount: sampleCount, sampleRate: sampleRate
        )
    }

    private static func samples(from start: Double, to end: Double, sampleCount: Int, sampleRate: Int) -> Range<Int>? {
        let lower = max(0, Int(start * Double(sampleRate)))
        let upper = min(sampleCount, Int(end * Double(sampleRate)))
        return upper > lower ? lower..<upper : nil
    }
}
