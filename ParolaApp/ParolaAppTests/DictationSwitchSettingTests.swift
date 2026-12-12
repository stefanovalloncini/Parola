import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
private func makeSwitchModel(_ name: String, ruleListsStandIns: RuleListsController.StandIns? = nil) -> AppModel {
    let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(name), ruleListsStandIns: ruleListsStandIns)
    model.settings.dictationPerAppOverridesJSON = "{}"
    model.settings.selectedLanguage = "en"
    return model
}

@MainActor
@Suite("Dictation corrections and spoken punctuation switches")
struct DictationSwitchSettingTests {
    @Test("both switches start as today: corrections on, spoken punctuation left to each style")
    func defaults() {
        let model = makeSwitchModel("dictation-switch-defaults")
        #expect(model.settings.dictationCorrectionsEnabled)
        #expect(model.settings.dictationSpokenPunctuation == nil)
        #expect(model.spokenPunctuationIsOn(withCleanup: true))
        #expect(!model.spokenPunctuationIsOn(withCleanup: false))
    }

    @Test("with the word list off for dictation, none of its entries runs on a take; snippets still do, and transcripts keep the list")
    func correctionsOff() async {
        let model = makeSwitchModel("dictation-switch-corrections")
        model.ruleLists.wordRules = [
            FindReplaceRule(find: "teh", replace: "the", wholeWord: true, appliesTo: .dictation),
            FindReplaceRule(find: "cat", replace: "dog", wholeWord: true),
        ]
        model.ruleLists.snippets = [Snippet(trigger: "sig", replacement: "the end")]

        let on = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")
        model.settings.dictationCorrectionsEnabled = false
        let off = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")

        #expect(on == "the dog the end")
        #expect(off == "teh cat the end")
        let allEnabled = model.ruleLists.wordRules.allSatisfy(\.enabled)
        #expect(allEnabled)
        #expect(model.ruleLists.transcriptPostProcessor.findReplaceRules.map(\.find) == ["cat"])
    }

    @Test("on the Voice style, new line becomes a line break only with spoken punctuation on")
    func spokenPunctuationOnVoice() async {
        let model = makeSwitchModel("dictation-switch-voice")
        let untouched = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")
        model.settings.dictationSpokenPunctuation = true
        let punctuated = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")
        model.settings.dictationSpokenPunctuation = false
        let off = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")

        #expect(untouched == "hello new line world")
        #expect(punctuated == "hello\nworld")
        #expect(off == "hello new line world")
    }

    @Test("both switches live on their panes, so the pane's Reset covers them")
    func panes() {
        #expect(SettingKey.keysByPane[.words]?.contains("dictationCorrectionsEnabled") == true)
        #expect(SettingKey.keysByPane[.dictation]?.contains("dictationSpokenPunctuation") == true)
        #expect(!SettingKey.paneResetSurvivors.contains("dictationCorrectionsEnabled"))
    }

    @Test("a learned word joins the list for dictation; Undo removes it and the pair is never learned again, nor with the switch off")
    func learnedWordUndo() throws {
        let model = makeSwitchModel("dictation-switch-learned", ruleListsStandIns: .init(canAnnounceLearnedWord: { true }))
        #expect(model.settings.learnsFromFixes)
        let pair = LearnedPair(heard: "cubernetes", written: "Kubernetes")
        let entry = try #require(model.ruleLists.learnFix(pair))
        #expect(model.ruleLists.wordRules.map(\.id) == [entry.id])
        #expect(entry.source == .learned && entry.appliesTo == .dictation)

        model.ruleLists.undoLearnedWord(entry.id)
        #expect(model.ruleLists.wordRules.isEmpty)
        #expect(model.ruleLists.learnFix(pair) == nil)
        #expect(model.ruleLists.learnFix(LearnedPair(heard: "Cubernetes", written: "kubernetes")) == nil)

        model.settings.learnsFromFixes = false
        #expect(model.ruleLists.learnFix(LearnedPair(heard: "jon smyth", written: "John Smith")) == nil)
        #expect(model.ruleLists.wordRules.isEmpty)
    }
}
