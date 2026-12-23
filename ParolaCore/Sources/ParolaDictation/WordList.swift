import Foundation
import ParolaCore

enum VocabularyPrompt {
    static func make(vocabulary: String, forms: [String], limit: Int) -> String? {
        let base = vocabulary.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        var seen = Set(base.split(whereSeparator: { $0 == "," || $0.isNewline }).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        })
        var prompt = base
        for candidate in forms {
            let form = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !form.isEmpty, seen.insert(form.lowercased()).inserted else { continue }
            let separator = prompt.isEmpty ? "" : (prompt.last.map { ".!?;:".contains($0) } == true ? " " : ", ")
            guard prompt.count + separator.count + form.count <= limit else { break }
            prompt += separator + form
        }
        return prompt.isEmpty ? nil : prompt
    }
}

extension FindReplaceRule {
    public init(correction: CorrectionRule, created: Date?) {
        self.init(
            id: correction.id, find: correction.from, replace: correction.to, caseSensitive: correction.caseSensitive,
            wholeWord: true, enabled: correction.enabled, appliesTo: .dictation, created: created
        )
    }

    /// The speech model's prompt: the custom vocabulary as typed, then the replacements of the entries that apply to dictation,
    /// starred ones first and then the most used, then `words`, once each and ignoring case, within `limit` characters.
    /// A regex entry is never sent; an entry that also applies to transcripts goes only once it is starred or has changed text,
    /// so a long imported list doesn't crowd out the words around the cursor. The vocabulary itself is never cut. Nil when all are empty.
    public static func vocabularyPrompt(vocabulary: String, rules: [FindReplaceRule], words: [String] = [], limit: Int = 600) -> String? {
        let candidates = rules.enumerated().filter { _, rule in
            rule.enabled && !rule.regex && rule.appliesTo.includesDictation
                && !rule.find.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (rule.starred || rule.appliesTo == .dictation || rule.hitCount > 0)
        }
        let ranked = candidates.sorted { lhs, rhs in
            if lhs.element.starred != rhs.element.starred { return lhs.element.starred }
            if lhs.element.hitCount != rhs.element.hitCount { return lhs.element.hitCount > rhs.element.hitCount }
            return lhs.offset < rhs.offset
        }
        return VocabularyPrompt.make(vocabulary: vocabulary, forms: ranked.map(\.element.replace) + words, limit: limit)
    }
}

extension FindReplaceRule {
    /// What the entries that apply to dictation write, for a translation to leave as it is: names, not everyday words.
    /// An entry written all in lowercase, such as "teh" into "the", is left out: it would keep every "the" from being translated.
    public static func keptInTranslation(_ rules: [FindReplaceRule]) -> [String] {
        let written = rules.filter { $0.enabled && !$0.regex && $0.appliesTo.includesDictation }
            .map { $0.replace.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Array(Set(written.filter { $0.contains(where: \.isLetter) && ($0 != $0.lowercased() || $0 == $0.uppercased()) }))
    }
}

/// Moves the dictation corrections and the Find & Replace rules into the one word list.
public enum WordListMigration {
    /// The word list after the move: the entries already in `wordRules`, then each correction as a dictation entry, then each
    /// Find & Replace rule as it was (both), skipping any entry whose id is already listed, so running it again adds nothing.
    /// Data that doesn't decode counts as no list. With the corrections switch off and Find & Replace rules to carry over, the
    /// corrections come over turned off: the switch then stays on, and covers dictation for the whole list.
    public static func merged(
        wordRules: Data?, corrections: Data?, findReplace: Data?, correctionsEnabled: Bool, now: Date = Date()
    ) -> (rules: [FindReplaceRule], correctionsEnabled: Bool) {
        let existing: [FindReplaceRule] = decoded(wordRules) ?? []
        let oldCorrections: [CorrectionRule] = decoded(corrections) ?? []
        let oldRules: [FindReplaceRule] = decoded(findReplace) ?? []
        let foldsSwitch = !correctionsEnabled && !oldRules.isEmpty
        var seen = Set(existing.map(\.id))
        var rules = existing
        for correction in oldCorrections where seen.insert(correction.id).inserted {
            var entry = FindReplaceRule(correction: correction, created: now)
            if foldsSwitch { entry.enabled = false }
            rules.append(entry)
        }
        for rule in oldRules where seen.insert(rule.id).inserted {
            var entry = rule
            entry.created = entry.created ?? now
            rules.append(entry)
        }
        return (rules, foldsSwitch ? true : correctionsEnabled)
    }

    private static func decoded<T: Decodable>(_ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
