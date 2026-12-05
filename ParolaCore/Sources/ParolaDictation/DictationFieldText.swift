import Foundation

/// The text on either side of the cursor in the field a dictation goes into. A selection sits between the two and is left out, since the dictation replaces it.
public struct DictationFieldText: Sendable, Hashable {
    public var before: String
    public var after: String

    public static let beforeLimit = 1000
    public static let afterLimit = 300

    public init(before: String, after: String) {
        self.before = before
        self.after = after
    }

    public var isBlank: Bool {
        before.allSatisfy(\.isWhitespace) && after.allSatisfy(\.isWhitespace)
    }

    /// Cuts `value` around the selected range Accessibility reports, in UTF-16 units. Nil for a secure field, a missing range or a field with no text.
    public static func around(
        _ value: String?, selection: (location: Int, length: Int)?, isSecure: Bool,
        beforeLimit: Int = beforeLimit, afterLimit: Int = afterLimit
    ) -> DictationFieldText? {
        guard !isSecure, let value, !value.isEmpty, let selection else { return nil }
        let text = value as NSString
        var start = min(max(selection.location, 0), text.length)
        var end = min(max(selection.location + max(selection.length, 0), start), text.length)
        if start < text.length {
            start = text.rangeOfComposedCharacterSequence(at: start).location
        }
        if selection.length <= 0 {
            end = start
        } else if end < text.length {
            let composed = text.rangeOfComposedCharacterSequence(at: end)
            if composed.location != end { end = composed.location + composed.length }
        }
        let field = DictationFieldText(
            before: tail(of: text.substring(to: start), limit: beforeLimit),
            after: head(of: text.substring(from: end), limit: afterLimit)
        )
        return field.isBlank ? nil : field
    }

    private static func tail(of text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let kept = text.suffix(limit)
        if text.dropLast(limit).last?.isWhitespace == true { return String(kept) }
        guard let space = kept.firstIndex(where: \.isWhitespace) else { return String(kept) }
        return String(kept[kept.index(after: space)...])
    }

    private static func head(of text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let kept = text.prefix(limit)
        if text.dropFirst(limit).first?.isWhitespace == true { return String(kept) }
        guard let space = kept.lastIndex(where: \.isWhitespace) else { return String(kept) }
        return String(kept[..<space])
    }

    /// Names and rare words for the speech model's prompt: capitalised words that don't open a sentence, and words with a digit or an inner capital. Nearest the cursor first, each once.
    public func promptWords() -> [String] {
        let beforeWords = Self.candidates(in: before, opensSentence: true)
        let afterWords = Self.candidates(in: after, opensSentence: Self.endsSentence(before))
        let beforeLength = before.count
        let ranked = beforeWords.map { (word: $0.word, distance: beforeLength - $0.end) }
            + afterWords.map { (word: $0.word, distance: $0.start) }
        var seen = Set<String>()
        return ranked
            .enumerated()
            .sorted { ($0.element.distance, $0.offset) < ($1.element.distance, $1.offset) }
            .compactMap { seen.insert($0.element.word.lowercased()).inserted ? $0.element.word : nil }
    }

    private static let sentenceEnders: Set<Character> = [".", "!", "?", "…"]
    private static let closingMarks: Set<Character> = ["\"", "'", "”", "’", ")", "»"]

    private static func endsSentence(_ text: String) -> Bool {
        if text.reversed().prefix(while: \.isWhitespace).contains(where: \.isNewline) { return true }
        let mark = text.reversed().first { !$0.isWhitespace && !closingMarks.contains($0) }
        return mark.map { sentenceEnders.contains($0) } ?? true
    }

    private static func candidates(in text: String, opensSentence: Bool) -> [(word: String, start: Int, end: Int)] {
        var found: [(word: String, start: Int, end: Int)] = []
        var atSentenceStart = opensSentence
        var token = ""
        var tokenStart = 0
        var offset = 0
        func close() {
            guard !token.isEmpty else { return }
            if let word = cleaned(token), isRare(word, atSentenceStart: atSentenceStart) {
                found.append((word, tokenStart, offset))
            }
            let mark = token.reversed().first { !closingMarks.contains($0) }
            atSentenceStart = mark.map { sentenceEnders.contains($0) } ?? atSentenceStart
            token = ""
        }
        for character in text {
            if character.isWhitespace {
                close()
                if character.isNewline { atSentenceStart = true }
            } else {
                if token.isEmpty { tokenStart = offset }
                token.append(character)
            }
            offset += 1
        }
        close()
        return found
    }

    private static func cleaned(_ token: String) -> String? {
        var word = Substring(token)
        while let first = word.first, !first.isLetter, !first.isNumber { word.removeFirst() }
        while let last = word.last, !last.isLetter, !last.isNumber { word.removeLast() }
        for possessive in ["'s", "’s"] where word.count > possessive.count + 1 && word.hasSuffix(possessive) {
            word.removeLast(possessive.count)
        }
        return word.count >= 2 ? String(word) : nil
    }

    private static func isRare(_ word: String, atSentenceStart: Bool) -> Bool {
        guard word.contains(where: \.isLetter) else { return false }
        if word.contains(where: \.isNumber) { return true }
        if word.dropFirst().contains(where: \.isUppercase) { return true }
        return !atSentenceStart && word.first?.isUppercase == true
    }
}
