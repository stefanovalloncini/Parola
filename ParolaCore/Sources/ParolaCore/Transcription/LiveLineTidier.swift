import Foundation

/// Tidies confirmed live lines as they print: the built-in hallucination filter and the post-processor,
/// keyed on the pinned language or what the take reads as so far. Merging waits for the finished take.
public struct LiveLineTidier: Sendable {
    /// Past this much text the language guess is settled, so a long feed doesn't re-read everything it has heard on each line.
    private static let guessSampleLength = 4000

    private let pinnedLanguage: String?
    private let postProcessor: TranscriptPostProcessor
    private let droppedLines: Set<String>
    private var heard: [TranscriptSegment] = []
    private var heardLength = 0
    private var settledLanguage: String?

    public init(language: String?, postProcessor: TranscriptPostProcessor = .orthographyOnly) {
        self.pinnedLanguage = language
        self.postProcessor = postProcessor
        self.droppedLines = HallucinationPhrases.matchSet.union(IgnoredSegments.patterns(of: postProcessor.ignoredRules))
    }

    /// Whether the whole line is one the rules drop: the check for an unconfirmed line, which keeps its words otherwise.
    public func dropsWholeLine(_ text: String) -> Bool {
        droppedLines.contains(IgnoredSegments.normalized(text))
    }

    /// The line as it should print, or nil when it is filler nobody said.
    public mutating func tidy(_ segment: TranscriptSegment) -> TranscriptSegment? {
        var line = segment
        line.text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.text.isEmpty, !IgnoredSegments.applyBuiltInDefaults(to: [line]).isEmpty else { return nil }
        let language = pinnedLanguage ?? guessedLanguage(after: line)
        let processed = postProcessor.apply(Transcript(segments: [line], language: language, modelName: ""))
        return processed.segments.first
    }

    private mutating func guessedLanguage(after line: TranscriptSegment) -> String {
        if let settledLanguage { return settledLanguage }
        heard.append(line)
        heardLength += line.text.count + 1
        let guess = TextLanguageGuess.dominantLanguage(of: heard) ?? "auto"
        if heardLength >= Self.guessSampleLength {
            settledLanguage = guess
            heard = []
        }
        return guess
    }
}
