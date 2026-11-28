import Foundation
import Testing
@testable import ParolaCore

@Suite("Replacement compiler")
struct ReplacementCompilerTests {
    private func word(_ find: String, _ replace: String, caseSensitive: Bool = false) -> CompiledReplacement? {
        ReplacementRule(find: find, replace: replace, match: .literalWord, caseSensitive: caseSensitive).compiled()
    }

    @Test("a blank or whitespace-only find compiles to nothing, whatever the mode")
    func whitespaceGate() {
        for match in [ReplacementRule.Match.substring, .literalWord, .wholeWord, .regex] {
            #expect(ReplacementRule(find: "", replace: "x", match: match, caseSensitive: false).compiled() == nil)
            #expect(ReplacementRule(find: " \t\n", replace: "x", match: match, caseSensitive: false).compiled() == nil)
        }
    }

    @Test("a word edge is anchored and a punctuation edge is not")
    func punctuationEdges() throws {
        let brb = try #require(word("brb!", "back"))
        #expect(brb.apply(to: "ok brb! now") == "ok back now")
        #expect(brb.apply(to: "xbrb! now") == "xbrb! now")
        let smile = try #require(word(":)", "S"))
        #expect(smile.apply(to: "hi:)there") == "hiSthere")
        let paren = try #require(word("(c)", "©"))
        #expect(paren.apply(to: "foo(c)bar") == "foo©bar")
    }

    @Test("letters, marks, digits and underscore all count as word characters")
    func oneWordClass() throws {
        let rule = try #require(word("foo", "X"))
        #expect(rule.apply(to: "foo foo_bar _foo food afoo foo2 foo\u{301} foo.") == "X foo_bar _foo food afoo foo2 foo\u{301} X.")
    }

    @Test("the replacement is literal for word rules and a template for regexes")
    func templates() throws {
        let literal = try #require(word("cost", "$1 \\0"))
        #expect(literal.apply(to: "the cost") == "the $1 \\0")
        let regex = try #require(ReplacementRule(find: "(a)(b)", replace: "$2$1", match: .regex, caseSensitive: true).compiled())
        #expect(regex.apply(to: "ab") == "ba")
    }

    @Test("case is folded unless the rule is case sensitive")
    func caseFlag() throws {
        #expect(try #require(word("api", "API")).apply(to: "Api") == "API")
        #expect(try #require(word("api", "API", caseSensitive: true)).apply(to: "Api") == "Api")
    }

    @Test("a pattern that does not compile is nil")
    func invalidRegex() {
        #expect(ReplacementRule(find: "(", replace: "", match: .regex, caseSensitive: false).compiled() == nil)
    }

    @Test("hasMatch agrees with apply")
    func hasMatchAgrees() throws {
        let rule = try #require(word("sig", "S"))
        #expect(rule.hasMatch(in: "a SIG here"))
        #expect(!rule.hasMatch(in: "signal"))
        let substring = try #require(ReplacementRule(find: "sig", replace: "S", match: .substring, caseSensitive: false).compiled())
        #expect(substring.hasMatch(in: "signal"))
    }

    @Test("the rule set tidies only text a rule changed")
    func ruleSetKeepsUntouchedText() {
        let set = FindReplaceRuleSet(rules: [FindReplaceRule(find: "um ", replace: "")])
        #expect(set.apply(to: "line one\nline two") == "line one\nline two")
        #expect(set.apply(to: "so um  yes") == "so yes")
        #expect(FindReplaceRuleSet(rules: [FindReplaceRule(find: "x", replace: "y", enabled: false)]).isEmpty)
    }

    @Test("a rule that fires collapses spaces and tabs but keeps line breaks")
    func lineBreaksSurvive() {
        let set = FindReplaceRuleSet(rules: [FindReplaceRule(find: "api", replace: "API")])
        #expect(set.apply(to: "first  line\nthe\t api") == "first line\nthe API")
    }
}
