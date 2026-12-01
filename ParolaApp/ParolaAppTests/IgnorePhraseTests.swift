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
        let before = model.ignoredSegmentRules.count
        let segment = TranscriptSegment(id: 4, start: 0, end: 2, text: "  Okay, that's all for today! ")
        #expect(model.offersIgnorePhrase(segment))
        model.beginIgnoringPhrase(of: segment)
        #expect(model.ignoredPhraseDraft?.text == "Okay, that's all for today!")
        #expect(model.ignoredSegmentRules.count == before)

        model.ignoredPhraseDraft?.text = "That's all for today"
        model.confirmIgnoredPhrase()
        #expect(model.ignoredPhraseDraft == nil)
        #expect(model.ignoredSegmentRules.count == before + 1)
        #expect(model.ignoredSegmentRules.last?.pattern == "That's all for today")

        model.beginIgnoringPhrase(of: segment)
        model.cancelIgnoredPhrase()
        #expect(model.ignoredSegmentRules.count == before + 1)
    }

    @Test("a long line is not offered")
    func longLineNotOffered() {
        let model = makeModel()
        let long = TranscriptSegment(id: 1, start: 0, end: 9, text: String(repeating: "word ", count: 20))
        #expect(!model.offersIgnorePhrase(long))
    }

    @Test("a pasted list adds each new phrase once and says how many")
    func pastedList() {
        let model = makeModel()
        model.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "[Music]")]
        let added = model.addIgnoredPhrases(fromList: "[music]\nOkay bye\n\n okay bye \nSee you")
        #expect(added == 2)
        #expect(model.ignoredSegmentRules.map(\.pattern) == ["[Music]", "Okay bye", "See you"])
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
        model.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "Thanks for watching!", enabled: false)]
        model.beginIgnoringPhrase(of: TranscriptSegment(id: 0, start: 0, end: 1, text: "thanks for watching"))
        model.confirmIgnoredPhrase()
        #expect(model.ignoredSegmentRules.count == 1)
        #expect(model.ignoredSegmentRules.first?.enabled == true)
        model.ignoredSegmentRules[0].enabled = false
        #expect(model.addIgnoredPhrases(fromList: "Thanks for watching\nBye") == 2)
        #expect(model.ignoredSegmentRules.map(\.enabled) == [true, true])
    }
}
