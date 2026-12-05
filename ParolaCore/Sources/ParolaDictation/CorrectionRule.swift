import Foundation
import ParolaCore

public struct CorrectionRule: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var from: String
    public var to: String
    public var caseSensitive: Bool
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        from: String,
        to: String,
        caseSensitive: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.caseSensitive = caseSensitive
        self.enabled = enabled
    }

    public enum CodingKeys: String, CodingKey {
        case id, from, to, caseSensitive, enabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        caseSensitive = try c.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public struct CorrectionRuleSet: TextPostProcessor, Sendable {
    public func process(_ text: String) async -> String { apply(to: text) }

    public let rules: [CorrectionRule]
    private let compiled: [CompiledReplacement]

    public init(rules: [CorrectionRule]) {
        self.rules = rules
        self.compiled = rules.compactMap { $0.enabled ? $0.replacementRule.compiled() : nil }
    }

    public func apply(to text: String) -> String {
        compiled.reduce(text) { $1.apply(to: $0) }
    }
}

extension CorrectionRule {
    /// The speech model's prompt: the custom vocabulary as typed, then the written form of each enabled correction, then `words`, once each and ignoring case, while the whole stays within `limit` characters. A form the vocabulary already lists is left out; the vocabulary itself is never cut. Nil when all are empty.
    public static func vocabularyPrompt(vocabulary: String, rules: [CorrectionRule], words: [String] = [], limit: Int = 600) -> String? {
        let base = vocabulary.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        var seen = Set(base.split(whereSeparator: { $0 == "," || $0.isNewline }).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        })
        var prompt = base
        let forms = rules.filter { $0.enabled && !$0.from.isEmpty }.map(\.to) + words
        for candidate in forms {
            let form = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !form.isEmpty, seen.insert(form.lowercased()).inserted else { continue }
            let separator = prompt.isEmpty ? "" : (prompt.last.map { ".!?;:".contains($0) } == true ? " " : ", ")
            guard prompt.count + separator.count + form.count <= limit else { break }
            prompt += separator + form
        }
        return prompt.isEmpty ? nil : prompt
    }

    /// Literal and word-bounded, with letters, marks, digits and `_` as word characters.
    var replacementRule: ReplacementRule {
        ReplacementRule(find: from, replace: to, match: .literalWord, caseSensitive: caseSensitive)
    }
}
