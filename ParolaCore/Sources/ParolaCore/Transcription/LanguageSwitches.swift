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
    /// With no text to go on, a line is taken for another language only on a clear hearing.
    static let switchCertainty = 0.7
    /// A window heard as the pinned language below this may hold a turn in another.
    static let windowCertainty = 0.9
    /// A language a doubtful window gave this much is one its lines are heard for.
    static let windowRunnerUp = 0.03
    static let minimumWindowWords = 3
    /// The languages the person reads, from macOS's preferred languages. A turn with nothing in its text to show its
    /// language is only taken for one of these: over noise Whisper hears languages nobody speaks (cafe noise as Arabic).
    static let spokenLanguages: Set<String> = Set(
        Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
    )
    /// How far a stretch decoded again reaches into the pause either side of it.
    static let pauseReach = 1.0
    /// One decode window, so a stretch decoded again keeps its own context.
    static let longestStretch = 28.0

    /// `windows` are the languages each decoded window was heard in, for the short turns nothing in the text gives away.
    static func redecoded(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        windows: [WindowLanguages.Heard] = [],
        speaks: Set<String> = spokenLanguages,
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        let readAs = segments.map { textLanguage(of: $0.text) }
        let others = Set(readAs.compactMap { $0 }).subtracting([pinned])
        guard !others.isEmpty else {
            return try await heardInWindows(
                segments, in: samples, pinned: pinned, windows: windows, speaks: speaks, options: options,
                sampleRate: sampleRate, detect: detect, decode: decode
            )
        }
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
            return try await heardInWindows(
                segments, in: samples, pinned: pinned, windows: windows, speaks: speaks, options: options,
                sampleRate: sampleRate, detect: detect, decode: decode
            )
        }
        for index in segments.indices where heard[index] == nil {
            heard[index] = try await language(of: segments[index], in: samples, among: candidates, sampleRate: sampleRate, detect: detect)
        }

        let out = try await decodedAgain(
            segments, heard: filled(heard, default: pinned), decodedAs: pinned, in: samples, options: options,
            sampleRate: sampleRate, decode: decode
        )
        ParolaLog.info(.engineWhisperKit, "decoded the stretches in another language again", [.count: .int(others.count)])
        return out
    }

    /// A short turn in another language comes out translated into the pinned one, so its text gives nothing away; the
    /// window it was decoded in does, as Whisper hears each window's language from the audio it already encoded. The
    /// lines of a window heard as another language, or not clearly as the pinned one, are heard one by one, and those
    /// heard clearly in another language are decoded again in it.
    private static func heardInWindows(
        _ segments: [TranscriptionSegment],
        in samples: [Float],
        pinned: String,
        windows: [WindowLanguages.Heard],
        speaks: Set<String>,
        options: DecodingOptions,
        sampleRate: Int,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        guard doubtful(windows, decodedAs: pinned, speaks: speaks) != nil else { return segments }
        var heard: [String?] = Array(repeating: nil, count: segments.count)
        for index in segments.indices {
            let text = segments[index].text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, let window = windows.last(where: { $0.text.contains(text) }),
                  let candidates = doubtful([window], decodedAs: pinned, speaks: speaks) else { continue }
            heard[index] = try await language(
                of: segments[index], in: samples, among: candidates, certainty: switchCertainty, sampleRate: sampleRate, detect: detect
            )
        }
        guard heard.contains(where: { $0 != nil && $0 != pinned }) else { return segments }
        ParolaLog.info(
            .engineWhisperKit, "heard short turns in another language",
            [.count: .int(heard.count(where: { $0 != nil && $0 != pinned }))]
        )
        return try await decodedAgain(
            segments, heard: heard.map { $0 ?? pinned }, decodedAs: pinned, in: samples, options: options,
            sampleRate: sampleRate, decode: decode
        )
    }

    /// Whether a window was heard as another language, or not clearly enough as the pinned one. A window that came out
    /// as a word or two is mostly silence, which Whisper hears as anything ("Grazie." over an Italian pause reads en 0.21).
    static func doubts(_ window: WindowLanguages.Heard, pinned: String) -> Bool {
        guard window.text.split(whereSeparator: \.isWhitespace).count >= minimumWindowWords else { return false }
        return window.language != pinned || (window.probabilities[pinned] ?? 0) < windowCertainty
    }

    /// The languages to hear lines among when windows decoded as `decodedAs` leave it in doubt, of those the person
    /// `speaks`; nil when none does.
    static func doubtful(
        _ windows: [WindowLanguages.Heard], decodedAs: String, speaks: Set<String> = spokenLanguages
    ) -> Set<String>? {
        let languages = windows.filter { doubts($0, pinned: decodedAs) }
            .flatMap { $0.probabilities.filter { $0.value >= windowRunnerUp }.keys }
            .filter(speaks.contains)
        let candidates = Set(languages).union([decodedAs])
        return candidates.count > 1 ? candidates : nil
    }

    /// A live decode writes everything it holds in one language, and its window often holds the end of one turn and
    /// the start of the next, so a line can be a translation with nothing in its text to show it. When the decode's
    /// window leaves its language in doubt, the lines it is about to print are heard for theirs, and a run heard in
    /// another is decoded again in it. `bounds` are where the lines around them end and start, for the pause reach.
    static func heard(
        _ lines: [TranscriptionSegment],
        in samples: [Float],
        decodedAs: String,
        among candidates: Set<String>,
        bounds: (before: Double?, after: Double?) = (nil, nil),
        options: DecodingOptions,
        sampleRate: Int = WhisperKit.sampleRate,
        detect: Detect,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        var heard: [String?] = []
        for line in lines {
            heard.append(try await language(
                of: line, in: samples, among: candidates, certainty: switchCertainty, sampleRate: sampleRate, detect: detect
            ))
        }
        guard heard.contains(where: { $0 != nil && $0 != decodedAs }) else { return lines }
        return try await decodedAgain(
            lines, heard: filled(heard, default: decodedAs), decodedAs: decodedAs, in: samples, bounds: bounds,
            options: options, sampleRate: sampleRate, decode: decode
        )
    }

    /// Each run of lines heard in another language than `decodedAs`, decoded again in it; the rest as they came.
    private static func decodedAgain(
        _ segments: [TranscriptionSegment],
        heard: [String],
        decodedAs: String,
        in samples: [Float],
        bounds: (before: Double?, after: Double?) = (nil, nil),
        options: DecodingOptions,
        sampleRate: Int,
        decode: Decode
    ) async throws -> [TranscriptionSegment] {
        var out: [TranscriptionSegment] = []
        for stretch in stretches(of: segments, heard: heard) {
            let lines = Array(segments[stretch.range])
            guard stretch.language != decodedAs,
                  let span = span(of: stretch.range, in: segments, bounds: bounds, sampleCount: samples.count, sampleRate: sampleRate)
            else {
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
            let spanEnd = Float(span.upperBound) / Float(sampleRate)
            out += again.map {
                var line = BlankFallbackRescue.shifted($0, bySamples: span.lowerBound, sampleRate: sampleRate)
                line.end = min(line.end, spanEnd)
                line.start = min(line.start, line.end)
                return line
            }
        }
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
        certainty: Double = audioCertainty,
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
              (probabilities[best] ?? 0) >= certainty else { return nil }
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
    private static func span(
        of range: Range<Int>, in segments: [TranscriptionSegment], bounds: (before: Double?, after: Double?),
        sampleCount: Int, sampleRate: Int
    ) -> Range<Int>? {
        let start = Double(segments[range.lowerBound].start)
        let end = Double(segments[range.upperBound - 1].end)
        let before = range.lowerBound > 0 ? Double(segments[range.lowerBound - 1].end) : bounds.before ?? -Double.infinity
        let after = range.upperBound < segments.count ? Double(segments[range.upperBound].start) : bounds.after ?? Double.infinity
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
