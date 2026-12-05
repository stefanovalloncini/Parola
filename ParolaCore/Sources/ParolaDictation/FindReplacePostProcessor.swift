import Foundation
import ParolaCore

/// The word list's entries, term packs included, applied to dictated text.
public struct FindReplacePostProcessor: TextPostProcessor {
    private let ruleSet: FindReplaceRuleSet

    public init(rules: [FindReplaceRule], hits: WordRuleHits? = nil) {
        ruleSet = FindReplaceRuleSet(rules: rules, hits: hits)
    }

    public var isEmpty: Bool { ruleSet.isEmpty }

    public func process(_ text: String) async -> String { ruleSet.apply(to: text) }
}
