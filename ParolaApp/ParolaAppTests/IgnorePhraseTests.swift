import Foundation
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Ignore a phrase")
struct IgnorePhraseTests {
    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("ignorephrase"))
    }

    @Test("Ignore This Phrase… opens the add flow with the line's text, and adds it only once confirmed")
    func prefilledFromALine() {
        let model = makeModel()
        let before = model.ruleLists.ignoredSegmentRules.count
        let segment = TranscriptSegment(id: 4, start: 0, end: 2, text: "  Okay, that's all for today! ")
        #expect(model.ruleLists.offersIgnorePhrase(segment))
        model.ruleLists.beginIgnoringPhrase(of: segment)
        #expect(model.ruleLists.ignoredPhraseDraft?.text == "Okay, that's all for today!")
        #expect(model.ruleLists.ignoredSegmentRules.count == before)

        model.ruleLists.ignoredPhraseDraft?.text = "That's all for today"
        model.ruleLists.confirmIgnoredPhrase()
        #expect(model.ruleLists.ignoredPhraseDraft == nil)
        #expect(model.ruleLists.ignoredSegmentRules.count == before + 1)
        #expect(model.ruleLists.ignoredSegmentRules.last?.pattern == "That's all for today")

        model.ruleLists.beginIgnoringPhrase(of: segment)
        model.ruleLists.cancelIgnoredPhrase()
        #expect(model.ruleLists.ignoredSegmentRules.count == before + 1)
    }

    @Test("a long line is not offered")
    func longLineNotOffered() {
        let model = makeModel()
        let long = TranscriptSegment(id: 1, start: 0, end: 9, text: String(repeating: "word ", count: 20))
        #expect(!model.ruleLists.offersIgnorePhrase(long))
    }

    @Test("a pasted list adds each new phrase once and says how many")
    func pastedList() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "[Music]")]
        let added = model.ruleLists.addIgnoredPhrases(fromList: "[music]\nOkay bye\n\n okay bye \nSee you")
        #expect(added == 2)
        #expect(model.ruleLists.ignoredSegmentRules.map(\.pattern) == ["[Music]", "Okay bye", "See you"])
    }

    @Test("Paste a List opens with the clipboard's first 500 lines, and none past 32,000 characters")
    func pastePrefillIsCapped() {
        #expect(PastedList.prefill("Okay bye\nSee you\n") == "Okay bye\nSee you\n")
        let lines = PastedList.prefill((1...600).map { "Phrase \($0)" }.joined(separator: "\n")).split(separator: "\n")
        #expect(lines.count == 500)
        #expect(lines.last == "Phrase 500")
        #expect(PastedList.prefill("Hi\n" + String(repeating: "x", count: 40_000) + "\nBye") == "Hi")
    }

    @Test("a phrase whose rule was turned off is turned back on and counted, not added twice")
    func turnsADisabledRuleBackOn() {
        let model = makeModel()
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "Thanks for watching!", enabled: false)]
        model.ruleLists.beginIgnoringPhrase(of: TranscriptSegment(id: 0, start: 0, end: 1, text: "thanks for watching"))
        model.ruleLists.confirmIgnoredPhrase()
        #expect(model.ruleLists.ignoredSegmentRules.count == 1)
        #expect(model.ruleLists.ignoredSegmentRules.first?.enabled == true)
        model.ruleLists.ignoredSegmentRules[0].enabled = false
        #expect(model.ruleLists.addIgnoredPhrases(fromList: "Thanks for watching\nBye") == 2)
        #expect(model.ruleLists.ignoredSegmentRules.map(\.enabled) == [true, true])
    }
}
