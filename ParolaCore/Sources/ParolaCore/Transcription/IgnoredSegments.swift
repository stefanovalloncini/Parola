import Foundation

public struct IgnoredSegmentRule: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var pattern: String
    public var enabled: Bool

    public init(id: UUID = UUID(), pattern: String, enabled: Bool = true) {
        self.id = id
        self.pattern = pattern
        self.enabled = enabled
    }
}

/// Drops segments whose entire text matches one of the rule patterns, ignoring case, surrounding
/// whitespace and surrounding punctuation. Patterns are matched against the full segment text, not
/// as substrings — a pattern of `"uh"` filters "Uh." but not "uh huh". A pattern made only of
/// punctuation, like "♪", matches any segment that is only punctuation.
public enum IgnoredSegments {
    public static func normalized(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: trimmed)
    }

    static func patterns(of rules: [IgnoredSegmentRule]) -> Set<String> {
        Set(
            rules
                .filter(\.enabled)
                .filter { !$0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { normalized($0.pattern) }
        )
    }

    public static func apply(
        rules: [IgnoredSegmentRule],
        to segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        let dropped = patterns(of: rules)
        guard !dropped.isEmpty else { return segments }
        return segments.filter { !dropped.contains(normalized($0.text)) }
    }

    /// Drops the built-in ``HallucinationPhrases`` list. Kept apart from ``apply(rules:to:)``
    /// so a frontend that already ran this pass doesn't run it a second time over user rules.
    public static func applyBuiltInDefaults(
        to segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        segments.filter { !HallucinationPhrases.matchSet.contains(normalized($0.text)) }
    }

    /// The longest line, in characters, offered to add as a phrase from a transcript.
    public static let phraseLengthLimit = 80

    /// Whether a transcript line is short enough to offer as a phrase to ignore.
    public static func offersAsPhrase(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !body.isEmpty && body.count <= phraseLengthLimit
    }

    /// The phrases of a pasted list, one per line, trimmed, leaving out blank lines and any phrase the list
    /// already gave or an existing rule covers; compared as ``apply(rules:to:)`` matches.
    public static func phrases(fromList text: String, existing: [IgnoredSegmentRule]) -> [String] {
        var seen = Set(
            existing
                .filter { !$0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { normalized($0.pattern) }
        )
        var phrases: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let phrase = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, seen.insert(normalized(phrase)).inserted else { continue }
            phrases.append(phrase)
        }
        return phrases
    }

    private static let trimmed = CharacterSet(charactersIn: ".!?…。！？,、♪-—¡¿")
        .union(.whitespacesAndNewlines)
}
