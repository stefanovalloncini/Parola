import Foundation
import Testing
@testable import ParolaCore

@Suite("Global find & replace")
struct GlobalFindReplaceTests {
    private func seg(_ id: Int, _ text: String) -> TranscriptSegment {
        TranscriptSegment(id: id, start: Double(id), end: Double(id) + 1, text: text)
    }

    private func segWithWords(_ id: Int, _ text: String) -> TranscriptSegment {
        let words = text.split(separator: " ").enumerated().map { index, word in
            WordTiming(id: "\(id)-\(index)", word: String(word), start: Double(index), end: Double(index) + 1, probability: 1)
        }
        return TranscriptSegment(id: id, start: Double(id), end: Double(id) + 1, text: text, words: words)
    }

    @Test("empty rules return segments unchanged")
    func empty() {
        let input = [seg(0, "Hello")]
        let out = GlobalFindReplace.apply(rules: [], to: input)
        #expect(out.map(\.text) == ["Hello"])
    }

    @Test("simple substring replace")
    func simpleReplace() {
        let rule = FindReplaceRule(find: "world", replace: "Parola")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "Hello world")])
        #expect(out.first?.text == "Hello Parola")
    }

    @Test("case-insensitive by default")
    func caseInsensitive() {
        let rule = FindReplaceRule(find: "hello", replace: "Hi")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "Hello world")])
        #expect(out.first?.text == "Hi world")
    }

    @Test("case-sensitive only matches same case")
    func caseSensitive() {
        let rule = FindReplaceRule(find: "hello", replace: "Hi", caseSensitive: true)
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "Hello world")])
        #expect(out.first?.text == "Hello world")
    }

    @Test("disabled rule keeps text unchanged")
    func disabled() {
        let rule = FindReplaceRule(find: "world", replace: "X", enabled: false)
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "Hello world")])
        #expect(out.first?.text == "Hello world")
    }

    @Test("empty find is a no-op")
    func emptyFind() {
        let rule = FindReplaceRule(find: "", replace: "X")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "Hello")])
        #expect(out.first?.text == "Hello")
    }

    @Test("regex rule replaces matches with template")
    func regex() {
        let rule = FindReplaceRule(find: "h(e)llo", replace: "h$1y", regex: true)
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "hello world")])
        #expect(out.first?.text == "hey world")
    }

    @Test("rules apply in order")
    func order() {
        let r1 = FindReplaceRule(find: "Parola", replace: "Word")
        let r2 = FindReplaceRule(find: "Word", replace: "Verb")
        let out = GlobalFindReplace.apply(rules: [r1, r2], to: [seg(0, "Hi Parola")])
        #expect(out.first?.text == "Hi Verb")
    }

    @Test("a segment emptied by replacement is dropped")
    func dropsEmptied() {
        let rule = FindReplaceRule(find: "ok", replace: "")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "ok"), seg(1, "Hello world"), seg(2, "Ok")])
        #expect(out.map(\.text) == ["Hello world"])
    }

    @Test("a segment left whitespace-only by replacement is dropped")
    func dropsWhitespaceOnly() {
        let rule = FindReplaceRule(find: "uh", replace: "")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, " uh "), seg(1, "real")])
        #expect(out.map(\.text) == ["real"])
    }

    @Test("collapses a double space left by a mid-segment deletion")
    func collapsesInternalWhitespace() {
        let rule = FindReplaceRule(find: "um", replace: "")
        let out = GlobalFindReplace.apply(rules: [rule], to: [seg(0, "well um okay")])
        #expect(out.first?.text == "well okay")
    }

    @Test("trims edge whitespace left by a deletion")
    func trimsEdgeWhitespace() {
        let leadRule = FindReplaceRule(find: "um", replace: "")
        let leading = GlobalFindReplace.apply(rules: [leadRule], to: [seg(0, "um well okay")])
        #expect(leading.first?.text == "well okay")
        let trailRule = FindReplaceRule(find: "okay", replace: "")
        let trailing = GlobalFindReplace.apply(rules: [trailRule], to: [seg(0, "well okay")])
        #expect(trailing.first?.text == "well")
    }

    private static let jfkWords: [(String, Double, Double)] = [
        ("And", 0.32, 0.68), ("so", 0.68, 1.1), ("my", 1.1, 1.34), ("fellow", 1.34, 1.74), ("Americans", 1.74, 2.26),
        ("ask", 2.26, 3.82), ("not", 3.82, 4.56), ("what", 4.56, 5.68), ("your", 5.68, 5.92), ("country", 5.92, 6.38),
        ("can", 6.38, 6.76), ("do", 6.76, 6.98), ("for", 6.98, 7.22), ("you,", 7.22, 8.06), ("ask", 8.36, 8.66),
        ("what", 8.66, 8.86), ("you", 8.86, 9.22), ("can", 9.22, 9.44), ("do", 9.44, 9.64), ("for", 9.64, 9.86),
        ("your", 9.86, 10.06), ("country.", 10.06, 10.46),
    ]

    private func jfk() -> TranscriptSegment {
        let words = Self.jfkWords.enumerated().map { index, word in
            WordTiming(id: "0-\(index)", word: word.0, start: word.1, end: word.2, probability: 0.9)
        }
        return TranscriptSegment(id: 0, start: 0, end: 10.5, text: Self.jfkWords.map(\.0).joined(separator: " "), words: words)
    }

    @Test("a whole-word swap keeps every word's timing")
    func wholeWordSwapKeepsTimings() throws {
        let rule = FindReplaceRule(find: "country", replace: "nation", wholeWord: true)
        let out = GlobalFindReplace.apply(rules: [rule], to: [jfk()])
        let words = try #require(out.first?.words)
        #expect(out.first?.text == "And so my fellow Americans ask not what your nation can do for you, ask what you can do for your nation.")
        #expect(words.count == 22)
        #expect(words[9].word == "nation" && words[9].start == 5.92 && words[9].end == 6.38)
        #expect(words[21].word == "nation." && words[21].start == 10.06 && words[21].end == 10.46)
        #expect(words.map(\.start) == Self.jfkWords.map(\.1))
    }

    @Test("words a match spans share the span's time, and the rest keep theirs")
    func spannedWordsShareTheirSpan() throws {
        let rule = FindReplaceRule(find: "my fellow Americans", replace: "dear friends")
        let out = GlobalFindReplace.apply(rules: [rule], to: [jfk()])
        let words = try #require(out.first?.words)
        #expect(words.count == 21)
        #expect(words[2].word == "dear" && words[2].start == 1.1)
        #expect(words[3].word == "friends" && words[3].end == 2.26)
        #expect(words[2].end == words[3].start)
        #expect(words[4].word == "ask" && words[4].start == 2.26 && words[4].end == 3.82)
        #expect(words.map(\.id) == (0..<21).map { "0-\($0)" })
    }

    @Test("a deleted word takes its timing with it")
    func deletedWordDropsItsTiming() throws {
        let rule = FindReplaceRule(find: "so", replace: "", wholeWord: true)
        let out = GlobalFindReplace.apply(rules: [rule], to: [jfk()])
        let words = try #require(out.first?.words)
        #expect(words.count == 21)
        #expect(words[1].word == "my" && words[1].start == 1.1)
    }

    @Test("word timings that never matched the text are dropped on a change")
    func mismatchedWordsAreDropped() {
        var input = segWithWords(0, "Hello world")
        input.text = "Hello there world"
        let rule = FindReplaceRule(find: "world", replace: "Parola")
        let out = GlobalFindReplace.apply(rules: [rule], to: [input])
        #expect(out.first?.text == "Hello there Parola")
        #expect(out.first?.words == nil)
    }

    @Test("an untouched segment keeps its word timings")
    func untouchedSegmentKeepsWords() {
        let rule = FindReplaceRule(find: "absent", replace: "X")
        let input = segWithWords(0, "Hello world")
        let out = GlobalFindReplace.apply(rules: [rule], to: [input])
        #expect(out.first?.text == "Hello world")
        #expect(out.first?.words == input.words)
    }

    @Test("a whitespace-only find rule never fires")
    func whitespaceOnlyFindInert() {
        let rule = FindReplaceRule(find: " ", replace: "_")
        let input = segWithWords(0, "Hello world")
        let out = GlobalFindReplace.apply(rules: [rule], to: [input])
        #expect(out.first?.text == "Hello world")
        #expect(out.first?.words == input.words)
    }

    @Test("rule round-trips through JSON")
    func jsonRoundTrip() throws {
        let rule = FindReplaceRule(find: "foo", replace: "bar", caseSensitive: true, regex: true)
        let data = try JSONEncoder().encode([rule])
        let decoded = try JSONDecoder().decode([FindReplaceRule].self, from: data)
        #expect(decoded.first?.find == "foo")
        #expect(decoded.first?.replace == "bar")
        #expect(decoded.first?.caseSensitive == true)
        #expect(decoded.first?.regex == true)
    }

    @Test("validate returns nil for a literal rule")
    func validateLiteral() {
        let rule = FindReplaceRule(find: "hello", replace: "hi")
        #expect(GlobalFindReplace.validate(rule) == nil)
    }

    @Test("validate returns nil for a well-formed regex")
    func validateGoodRegex() {
        let rule = FindReplaceRule(find: "h(e)llo", replace: "h$1y", regex: true)
        #expect(GlobalFindReplace.validate(rule) == nil)
    }

    @Test("validate returns a reason for an invalid regex")
    func validateBadRegex() {
        let rule = FindReplaceRule(find: "h(ello", replace: "bye", regex: true)
        #expect(GlobalFindReplace.validate(rule) != nil)
    }
}
