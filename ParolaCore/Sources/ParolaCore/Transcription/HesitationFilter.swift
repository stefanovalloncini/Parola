import Foundation

/// Drops the hesitations a language fills pauses with ("um" and "uh" in English, "eh" and "ehm" in Italian), together with their word timings. Another language, or a transcript with none, passes through untouched.
public enum HesitationFilter {
    public static func apply(to segments: [TranscriptSegment], language: String?) -> [TranscriptSegment] {
        guard let rules = Rules(language: language) else { return segments }
        return segments.compactMap { filtered($0, rules: rules) }
    }

    private struct Rules {
        let words: Set<String>
        let keepsQuestionTags: Bool
        let keepsAcronyms: Set<String>

        init?(language: String?) {
            switch Self.primaryCode(of: language) {
            case "en":
                words = ["um", "uh", "uhm", "er", "erm"]
                keepsQuestionTags = false
                keepsAcronyms = ["ER"]
            case "it":
                words = ["eh", "ehm", "uhm"]
                keepsQuestionTags = true
                keepsAcronyms = []
            default:
                return nil
            }
        }

        private static func primaryCode(of language: String?) -> String? {
            language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        }
    }

    /// A whitespace-separated piece of text with the punctuation around its word set apart, so a hesitation can leave and take only its own punctuation with it.
    private struct Token {
        let original: String
        let lead: String
        var core: String
        var trail: String
        var changed = false

        init(_ text: String) {
            original = text
            let isWordCharacter: (Character) -> Bool = { $0.isLetter || $0.isNumber }
            let characters = Array(text)
            guard let first = characters.firstIndex(where: isWordCharacter),
                  let last = characters.lastIndex(where: isWordCharacter)
            else {
                lead = text
                core = ""
                trail = ""
                return
            }
            lead = String(characters[..<first])
            core = String(characters[first...last])
            trail = String(characters[(last + 1)...])
        }

        var output: String { changed ? lead + core + trail : original }

        var endsSentence: Bool {
            guard let last = trail.last, ".?!".contains(last) else { return false }
            return !trail.hasSuffix("..") && !trail.hasSuffix("…")
        }

        mutating func end(with terminal: Character) {
            while let last = trail.last, ",;:".contains(last) { trail.removeLast() }
            trail.append(terminal)
            changed = true
        }

        mutating func capitalize() {
            guard let first = core.first, first.isLowercase, core == core.lowercased() else { return }
            core = first.uppercased() + core.dropFirst()
            changed = true
        }
    }

    private static let pausePunctuation = Set(",.;:!?…–—-")

    /// Only a bare hesitation goes: one inside quotes or brackets stays, so no mark is left without its partner.
    private static func isHesitation(_ token: Token, followedBy next: Token?, rules: Rules) -> Bool {
        guard rules.words.contains(token.core.lowercased()), !rules.keepsAcronyms.contains(token.core),
              token.lead.isEmpty, token.trail.allSatisfy(pausePunctuation.contains)
        else { return false }
        if rules.keepsQuestionTags, token.trail.contains("?") || next?.original.hasPrefix("?") == true { return false }
        return true
    }

    /// The tokens that stay, each with where it stood, or nil when nothing was a hesitation. A hesitation's closing full stop, question mark or exclamation mark moves back onto the word before it, and the word after one that began a sentence takes the capital.
    private static func filter(_ tokens: [Token], rules: Rules) -> (kept: [Token], origins: [Int])? {
        var kept: [Token] = []
        var origins: [Int] = []
        var capitalizeNext = false
        var dropped = false
        for (index, token) in tokens.enumerated() {
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            guard isHesitation(token, followedBy: next, rules: rules) else {
                var token = token
                if capitalizeNext {
                    token.capitalize()
                    capitalizeNext = false
                }
                kept.append(token)
                origins.append(index)
                continue
            }
            dropped = true
            if token.core.first?.isUppercase == true, kept.last?.endsSentence ?? true { capitalizeNext = true }
            if token.endsSentence, let terminal = token.trail.last, var previous = kept.popLast() {
                if !previous.endsSentence { previous.end(with: terminal) }
                kept.append(previous)
            }
        }
        return dropped ? (kept, origins) : nil
    }

    private static func filtered(_ segment: TranscriptSegment, rules: Rules) -> TranscriptSegment? {
        let pieces = segment.text.split(whereSeparator: \.isWhitespace).map { Token(String($0)) }
        guard !pieces.isEmpty else { return segment }
        var out = segment
        if let text = filter(pieces, rules: rules) {
            guard !text.kept.isEmpty else { return nil }
            out.text = text.kept.map(\.output).joined(separator: " ")
        }
        if let words = segment.words, !words.isEmpty,
           let timed = filter(words.map { Token($0.word.trimmingCharacters(in: .whitespaces)) }, rules: rules) {
            let remaining = zip(timed.kept, timed.origins).enumerated().map { position, pair in
                var word = words[pair.1]
                if pair.0.changed { word.word = pair.0.output }
                word.id = "\(segment.id)-\(position)"
                return word
            }
            out.words = remaining.isEmpty ? nil : remaining
        }
        return out
    }
}
