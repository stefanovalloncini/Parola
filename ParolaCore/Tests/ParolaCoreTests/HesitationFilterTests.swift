import Foundation
import Testing
@testable import ParolaCore

@Suite("Hesitation filter")
struct HesitationFilterTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let language: String
        let before: String
        let after: String?
        var testDescription: String { "\(language): \(before)" }
    }

    private static let rows: [Row] = [
        Row(language: "en", before: "Um, so I think we should.", after: "So I think we should."),
        Row(language: "en", before: "I think, uh, we should.", after: "I think, we should."),
        Row(language: "en", before: "And then, uh.", after: "And then."),
        Row(language: "en", before: "Uh.", after: nil),
        Row(language: "en", before: "Uh-huh, that works.", after: "Uh-huh, that works."),
        Row(language: "it", before: "Eh, non lo so.", after: "Non lo so."),
        Row(language: "it", before: "Allora ehm vediamo.", after: "Allora vediamo."),
        Row(language: "it", before: "Bello, eh?", after: "Bello, eh?"),
        Row(language: "de", before: "Er kommt um fünf.", after: "Er kommt um fünf."),
        Row(language: "en", before: "She went to the ER.", after: "She went to the ER."),
        Row(language: "en", before: "“Um,” he said.", after: "“Um,” he said."),
        Row(language: "en-US", before: "Well, uhm, maybe.", after: "Well, maybe."),
    ]

    @Test("text and punctuation follow the word that went", arguments: rows)
    func table(_ row: Row) {
        let out = HesitationFilter.apply(to: [TranscriptSegment(id: 0, start: 0, end: 2, text: row.before)], language: row.language)

        #expect(out.map(\.text) == (row.after.map { [$0] } ?? []))
    }

    @Test("a dropped word takes its timing, the others keep theirs and the ids follow their places")
    func timingsStayInStep() throws {
        func word(_ text: String, _ index: Int, _ start: Double) -> WordTiming {
            WordTiming(id: "4-\(index)", word: text, start: start, end: start + 0.2, probability: 0.9)
        }
        let words = [word("I", 0, 1.0), word("think,", 1, 1.3), word("uh,", 2, 1.7), word("we", 3, 2.2), word("should.", 4, 2.5)]
        let segment = TranscriptSegment(id: 4, start: 1.0, end: 2.9, text: "I think, uh, we should.", words: words)

        let out = try #require(HesitationFilter.apply(to: [segment], language: "en").first)

        #expect(out.text == "I think, we should.")
        #expect(out.words?.map(\.word) == ["I", "think,", "we", "should."])
        #expect(out.words?.map(\.start) == [1.0, 1.3, 2.2, 2.5])
        #expect(out.words?.map(\.id) == ["4-0", "4-1", "4-2", "4-3"])
        #expect(out.start == 1.0 && out.end == 2.9)
    }

    @Test("the word after a dropped opener takes the capital in the timings too")
    func openerCapitalReachesTheWords() throws {
        let words = [
            WordTiming(id: "0-0", word: "Um,", start: 0, end: 0.3, probability: 0.9),
            WordTiming(id: "0-1", word: "so", start: 0.4, end: 0.6, probability: 0.9),
            WordTiming(id: "0-2", word: "yes.", start: 0.6, end: 0.9, probability: 0.9),
        ]
        let segment = TranscriptSegment(id: 0, start: 0, end: 0.9, text: "Um, so yes.", words: words)

        let out = try #require(HesitationFilter.apply(to: [segment], language: "en").first)

        #expect(out.text == "So yes.")
        #expect(out.words?.map(\.word) == ["So", "yes."])
        #expect(out.words?.map(\.start) == [0.4, 0.6])
    }
}
