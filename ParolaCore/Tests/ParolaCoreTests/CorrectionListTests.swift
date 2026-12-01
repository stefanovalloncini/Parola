import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Pasted correction list")
struct CorrectionListTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let line: String
        let pair: CorrectionList.Pair?
        var testDescription: String { line }

        init(_ line: String, _ from: String? = nil, _ to: String? = nil) {
            self.line = line
            pair = from.map { CorrectionList.Pair(from: $0, to: to ?? "") }
        }
    }

    @Test("each way of writing a pair gives the same correction, trimmed", arguments: [
        Case("q three → Q3", "q three", "Q3"),
        Case("q three -> Q3", "q three", "Q3"),
        Case("q three = Q3", "q three", "Q3"),
        Case("q three\tQ3", "q three", "Q3"),
        Case("q three, Q3", "q three", "Q3"),
        Case("  q three   →   Q3  ", "q three", "Q3"),
        Case("e.g. -> for example, say", "e.g.", "for example, say"),
        Case("cost = 3, more\twith a tab", "cost = 3, more", "with a tab"),
        Case("a → b -> c", "a", "b -> c"),
        Case("no separator here"),
        Case("q three →"),
        Case("→ Q3"),
        Case(" , "),
    ])
    func oneLine(_ example: Case) {
        let list = CorrectionList(example.line, existing: [])
        #expect(list.pairs == (example.pair.map { [$0] } ?? []))
        #expect(list.emptySide == (example.pair == nil ? 1 : 0))
        #expect(list.alreadyThere == 0)
    }

    @Test("blank lines are left out unnamed; a heard already in the rules or earlier in the list is already there")
    func countsWhatItSkips() {
        let existing = [CorrectionRule(from: "Q three", to: "Q3"), CorrectionRule(from: "", to: "")]
        let text = "q three -> Q 3\n\n   \nkay pee eye = KPI\r\nKAY PEE EYE = kpi\nlonely\nsee ess vee\tCSV\n"
        let list = CorrectionList(text, existing: existing)
        #expect(list.pairs == [
            CorrectionList.Pair(from: "kay pee eye", to: "KPI"),
            CorrectionList.Pair(from: "see ess vee", to: "CSV"),
        ])
        #expect(list.alreadyThere == 2)
        #expect(list.emptySide == 1)
        #expect(list.skipped == 3)
    }
}
