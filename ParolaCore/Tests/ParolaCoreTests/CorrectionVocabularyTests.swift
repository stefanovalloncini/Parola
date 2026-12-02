import Foundation
import Testing
@testable import ParolaDictation

@Suite("Corrections as speech vocabulary")
struct CorrectionVocabularyTests {
    private let rules = [
        CorrectionRule(from: "q three", to: "Q3"),
        CorrectionRule(from: "para la", to: "Parola"),
        CorrectionRule(from: "off rule", to: "Hidden", enabled: false),
        CorrectionRule(from: "", to: "NoHeard"),
        CorrectionRule(from: "um", to: ""),
        CorrectionRule(from: "cue three", to: "q3"),
        CorrectionRule(from: "kubernetes", to: "Kubernetes"),
    ]

    @Test("the enabled corrections' written forms follow the vocabulary, once each")
    func writtenFormsFollow() {
        let prompt = CorrectionRule.vocabularyPrompt(vocabulary: "Marco, Kubernetes", rules: rules)
        #expect(prompt == "Marco, Kubernetes, Q3, Parola")
    }

    @Test("no vocabulary gives the written forms alone, and nothing to add gives the vocabulary or nil")
    func emptySides() {
        #expect(CorrectionRule.vocabularyPrompt(vocabulary: "  ", rules: rules) == "Q3, Parola, Kubernetes")
        #expect(CorrectionRule.vocabularyPrompt(vocabulary: "Marco", rules: []) == "Marco")
        #expect(CorrectionRule.vocabularyPrompt(vocabulary: "", rules: []) == nil)
    }

    @Test("the forms stop before the prompt passes the limit, and the vocabulary is never cut")
    func capped() {
        let long = (1...50).map { CorrectionRule(from: "w\($0)", to: "Word\($0)") }
        let prompt = CorrectionRule.vocabularyPrompt(vocabulary: "Marco", rules: long, limit: 40)
        #expect(prompt == "Marco, Word1, Word2, Word3, Word4, Word5")
        let vocabulary = String(repeating: "x", count: 50)
        #expect(CorrectionRule.vocabularyPrompt(vocabulary: vocabulary, rules: long, limit: 40) == vocabulary)
    }
}
