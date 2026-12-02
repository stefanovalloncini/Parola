import Foundation

/// Takes the dash off a line that starts with "- ", the mark a speech model writes where the speaker changes,
/// with the word timing that carries it. A dash with no space after it, such as a minus sign, stays.
public enum LeadingDashes {
    public static func removed(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.map(removed)
    }

    private static func removed(from segment: TranscriptSegment) -> TranscriptSegment {
        let text = segment.text.drop { $0.isWhitespace }
        guard text.first == "-", let next = text.dropFirst().first, next.isWhitespace else { return segment }
        let rest = text.dropFirst().drop { $0.isWhitespace }
        guard !rest.isEmpty else { return segment }
        var out = segment
        out.text = String(rest)
        if let words = segment.words, let first = words.first, first.word.trimmingCharacters(in: .whitespaces) == "-" {
            let kept = Array(words.dropFirst())
            out.words = kept.isEmpty ? nil : kept
        }
        return out
    }
}
