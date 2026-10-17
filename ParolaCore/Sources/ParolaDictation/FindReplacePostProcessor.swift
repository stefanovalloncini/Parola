import Foundation
import ParolaCore

/// The Find & Replace rules, term packs included, applied to dictated text.
public struct FindReplacePostProcessor: TextPostProcessor {
    private let ruleSet: FindReplaceRuleSet

    public init(rules: [FindReplaceRule]) {
        ruleSet = FindReplaceRuleSet(rules: rules)
    }

    public var isEmpty: Bool { ruleSet.isEmpty }

    public func process(_ text: String) async -> String { ruleSet.apply(to: text) }
}
