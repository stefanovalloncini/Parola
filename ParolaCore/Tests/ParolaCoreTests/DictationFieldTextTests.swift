import Foundation
import Testing
@testable import ParolaDictation

@Suite("Text around the dictation cursor")
struct DictationFieldTextTests {
    private func cut(_ text: String, at location: Int, length: Int = 0, before: Int = 1000, after: Int = 300) -> DictationFieldText? {
        DictationFieldText.around(text, selection: (location, length), isSecure: false, beforeLimit: before, afterLimit: after)
    }

    @Test("the cursor at the start, in the middle and at the end splits the text there")
    func cursorPositions() {
        #expect(cut("Hello world", at: 0) == DictationFieldText(before: "", after: "Hello world"))
        #expect(cut("Hello world", at: 6) == DictationFieldText(before: "Hello ", after: "world"))
        #expect(cut("Hello world", at: 11) == DictationFieldText(before: "Hello world", after: ""))
    }

    @Test("a selection is left out, since the dictation replaces it")
    func selectionLeftOut() {
        #expect(cut("Dear Anna, thanks", at: 5, length: 4) == DictationFieldText(before: "Dear ", after: ", thanks"))
    }

    @Test("an empty or blank field, a missing range or a secure field gives nothing")
    func nothing() {
        #expect(cut("", at: 0) == nil)
        #expect(cut("   \n", at: 2) == nil)
        #expect(DictationFieldText.around("Hello", selection: nil, isSecure: false) == nil)
        #expect(DictationFieldText.around("hunter2", selection: (7, 0), isSecure: true) == nil)
    }

    @Test("a long field keeps a window around the cursor, cut at word edges")
    func window() {
        let field = cut("one two three four five six seven eight", at: 19, before: 12, after: 10)
        #expect(field == DictationFieldText(before: "three four ", after: "five six"))
        #expect(cut("one two three", at: 3, before: 2, after: 4)?.after == " two")
    }

    @Test("UTF-16 ranges from Accessibility never split an emoji or a composed character")
    func composedCharacters() {
        let text = "Ciao 👋🏽 café"
        #expect(cut(text, at: 5)?.after == "👋🏽 café")
        #expect(cut(text, at: 7) == DictationFieldText(before: "Ciao ", after: "👋🏽 café"))
        let decomposed = "cafe\u{301} bar"
        #expect(cut(decomposed, at: 4, length: 0) == DictationFieldText(before: "caf", after: "e\u{301} bar"))
        #expect(cut(decomposed, at: 3, length: 1) == DictationFieldText(before: "caf", after: " bar"))
        #expect(cut("Hi", at: 99) == DictationFieldText(before: "Hi", after: ""))
    }

    @Test("prompt words are names and rare words, nearest the cursor first, each once")
    func promptWords() {
        let field = DictationFieldText(
            before: "Meeting with Marco about iOS26 tomorrow. The Q3 plan from Marco and Giulia is ",
            after: " ready, says Bob."
        )
        #expect(field.promptWords() == ["Giulia", "Bob", "Marco", "Q3", "iOS26"])
    }

    @Test("a capital after a line break or at the start of the window opens a sentence, not a name")
    func sentenceStarts() {
        let field = DictationFieldText(before: "Thanks for this\nRegards, Paolo's team", after: "")
        #expect(field.promptWords() == ["Paolo"])
        #expect(DictationFieldText(before: "Done. ", after: "Next step").promptWords().isEmpty)
        #expect(DictationFieldText(before: "talked to ", after: "Next week").promptWords() == ["Next"])
    }

    @Test("an online clean-up gets the field only with the second switch; the Mac's always when the first is on")
    func onlineGate() {
        #expect(DictationContextConfig.sendsField(useField: true, toOnlineServices: false, cleanupIsOnline: false))
        #expect(!DictationContextConfig.sendsField(useField: true, toOnlineServices: false, cleanupIsOnline: true))
        #expect(DictationContextConfig.sendsField(useField: true, toOnlineServices: true, cleanupIsOnline: true))
        #expect(!DictationContextConfig.sendsField(useField: false, toOnlineServices: true, cleanupIsOnline: false))
    }

    @Test("the prompt marks the cursor, and a tight budget cuts the field's far ends first")
    func promptAndShrink() {
        let context = DictationContext(field: DictationFieldText(before: "far away. Dear Anna, ", after: " see you soon"))
        let block = context.promptBlock()
        #expect(block.contains("<TEXT_AROUND_CURSOR>far away. Dear Anna, [CURSOR] see you soon</TEXT_AROUND_CURSOR>"))
        #expect(!block.contains("selected text, clipboard"))
        let kept = context.shrunk { ($0.field?.before.count ?? 0) + ($0.field?.after.count ?? 0) <= 11 }
        #expect(kept.field == DictationFieldText(before: "Dear Anna, ", after: ""))
    }

    @Test("field words follow the vocabulary and corrections inside the prompt's limit")
    func budget() {
        let prompt = CorrectionRule.vocabularyPrompt(
            vocabulary: "Parola", rules: [CorrectionRule(from: "q three", to: "Q3")],
            words: ["q3", "Giulia", "Bartholomew"], limit: 22
        )
        #expect(prompt == "Parola, Q3, Giulia")
    }
}
