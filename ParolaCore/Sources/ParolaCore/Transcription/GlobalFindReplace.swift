import Foundation

public struct FindReplaceRule: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var find: String
    public var replace: String
    public var caseSensitive: Bool
    public var regex: Bool
    public var wholeWord: Bool
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        find: String,
        replace: String,
        caseSensitive: Bool = false,
        regex: Bool = false,
        wholeWord: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.find = find
        self.replace = replace
        self.caseSensitive = caseSensitive
        self.regex = regex
        self.wholeWord = wholeWord
        self.enabled = enabled
    }

    /// Regex and whole words exclude each other: turning one on turns the other off.
    public mutating func setRegex(_ on: Bool) {
        regex = on
        if on { wholeWord = false }
    }

    public mutating func setWholeWord(_ on: Bool) {
        wholeWord = on
        if on { regex = false }
    }

    private enum CodingKeys: String, CodingKey {
        case id, find, replace, caseSensitive, regex, wholeWord, enabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        find = try c.decode(String.self, forKey: .find)
        replace = try c.decode(String.self, forKey: .replace)
        caseSensitive = try c.decode(Bool.self, forKey: .caseSensitive)
        regex = try c.decode(Bool.self, forKey: .regex)
        wholeWord = try c.decodeIfPresent(Bool.self, forKey: .wholeWord) ?? false
        enabled = try c.decode(Bool.self, forKey: .enabled)
    }
}

public enum GlobalFindReplace {
    /// Returns nil if the rule is valid for use; otherwise the user-facing reason.
    public static func validate(_ rule: FindReplaceRule) -> String? {
        guard rule.regex else { return nil }
        let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
        do {
            _ = try NSRegularExpression(pattern: rule.find, options: options)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Applies the enabled rules to each segment's text in order, then collapses the whitespace
    /// runs a deletion rule leaves behind (so removing a mid-sentence word doesn't leave a double
    /// space) and trims the edges. A segment left empty is dropped, so a deletion rule can't leave
    /// a blank cue/line behind. A changed segment keeps the timing of every word a rule swapped one
    /// for one; words a match spans share their span's time, and timings that no longer line up with
    /// the text at all are dropped (karaoke falls back to the char-based estimate).
    public static func apply(
        rules: [FindReplaceRule],
        to segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        let set = FindReplaceRuleSet(rules: rules)
        guard !set.isEmpty else { return segments }
        return segments.compactMap { seg in
            var copy = seg
            copy.text = set.tidied(set.replacing(in: seg.text))
            guard !copy.text.isEmpty else { return nil }
            if copy.text != seg.text {
                copy.words = seg.words.flatMap { remapped($0, from: seg.text, to: copy.text, segmentID: seg.id) }
            }
            return copy
        }
    }

    /// The words carried onto the rewritten text, or nil when they never matched the old text word for word.
    static func remapped(_ words: [WordTiming], from oldText: String, to newText: String, segmentID: Int) -> [WordTiming]? {
        let oldTokens = tokens(of: oldText)
        guard words.map({ $0.word.trimmingCharacters(in: .whitespacesAndNewlines) }) == oldTokens else { return nil }
        let newTokens = tokens(of: newText)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in newTokens.difference(from: oldTokens) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [WordTiming] = []
        var i = 0
        var j = 0
        while i < words.count || j < newTokens.count {
            if i < words.count, j < newTokens.count, !removed.contains(i), !inserted.contains(j) {
                var kept = words[i]
                kept.word = newTokens[j]
                result.append(kept)
                i += 1
                j += 1
                continue
            }
            var span: [WordTiming] = []
            var spoken: [String] = []
            while i < words.count, removed.contains(i) {
                span.append(words[i])
                i += 1
            }
            while j < newTokens.count, inserted.contains(j) {
                spoken.append(newTokens[j])
                j += 1
            }
            if span.isEmpty, spoken.isEmpty { return nil }
            guard !spoken.isEmpty else { continue }
            if span.isEmpty {
                // A pure insertion borrows the time of the word after it, or of the one before.
                if i < words.count, j < newTokens.count {
                    span.append(words[i])
                    spoken.append(newTokens[j])
                    i += 1
                    j += 1
                } else if let previous = result.popLast() {
                    span.append(previous)
                    spoken.insert(previous.word, at: 0)
                } else {
                    return nil
                }
            }
            result.append(contentsOf: spread(spoken, over: span))
        }
        return result.enumerated().map { index, word in
            var numbered = word
            numbered.id = "\(segmentID)-\(index)"
            return numbered
        }
    }

    private static func tokens(of text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The span's time shared out by each new word's length.
    private static func spread(_ spoken: [String], over span: [WordTiming]) -> [WordTiming] {
        guard let first = span.first, let last = span.last else { return [] }
        let total = Double(spoken.reduce(0) { $0 + $1.count })
        let length = last.end - first.start
        let probability = span.map(\.probability).min() ?? first.probability
        var cursor = first.start
        return spoken.enumerated().map { index, text in
            let end = index == spoken.count - 1 ? last.end : cursor + length * Double(text.count) / max(total, 1)
            defer { cursor = end }
            return WordTiming(id: first.id, word: text, start: cursor, end: end, probability: probability, speaker: first.speaker)
        }
    }
}

/// The enabled rules compiled once, for text that arrives one utterance at a time.
public struct FindReplaceRuleSet: Sendable {
    private let compiled: [CompiledReplacement]
    private let hasActiveRules: Bool

    public init(rules: [FindReplaceRule]) {
        let active = rules.filter(\.enabled).map(\.replacementRule).filter { !$0.isBlank }
        hasActiveRules = !active.isEmpty
        // A regex that doesn't compile changes nothing, but its text is still tidied.
        compiled = active.compactMap { $0.compiled() }
    }

    public var isEmpty: Bool { !hasActiveRules }

    func replacing(in text: String) -> String {
        compiled.reduce(text) { $1.apply(to: $0) }
    }

    func tidied(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Leaves text no rule touched exactly as it came. After a rule fires, runs of spaces and tabs collapse; line breaks stay.
    public func apply(to text: String) -> String {
        let replaced = replacing(in: text)
        guard replaced != text else { return text }
        return replaced
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension FindReplaceRule {
    /// Foundation's substring search for a plain rule, so "café" still finds a decomposed "café".
    var replacementRule: ReplacementRule {
        let match: ReplacementRule.Match = regex ? .regex : wholeWord ? .wholeWord : .substring
        return ReplacementRule(find: find, replace: replace, match: match, caseSensitive: caseSensitive)
    }
}
