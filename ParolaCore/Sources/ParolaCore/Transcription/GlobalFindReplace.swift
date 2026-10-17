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
    /// a blank cue/line behind. A segment whose text actually changes loses its word timings, which
    /// no longer line up with the rewritten text (karaoke falls back to the char-based estimate).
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
            if copy.text != seg.text { copy.words = nil }
            return copy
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
