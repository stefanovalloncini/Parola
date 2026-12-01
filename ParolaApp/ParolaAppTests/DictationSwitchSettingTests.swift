import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
private func makeSwitchModel(_ name: String) -> AppModel {
    let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(name))
    model.dictationPerAppOverridesJSON = "{}"
    model.selectedLanguage = "en"
    return model
}

@MainActor
@Suite("Dictation corrections and spoken punctuation switches")
struct DictationSwitchSettingTests {
    @Test("both switches start as today: corrections on, spoken punctuation left to each style")
    func defaults() {
        let model = makeSwitchModel("dictation-switch-defaults")
        #expect(model.dictationCorrectionsEnabled)
        #expect(model.dictationSpokenPunctuation == nil)
        #expect(model.spokenPunctuationIsOn(withCleanup: true))
        #expect(!model.spokenPunctuationIsOn(withCleanup: false))
    }

    @Test("with corrections off, no correction or Find & Replace rule runs, and snippets still do")
    func correctionsOff() async {
        let model = makeSwitchModel("dictation-switch-corrections")
        model.correctionRules = [CorrectionRule(from: "teh", to: "the")]
        model.findReplaceRules = [FindReplaceRule(find: "cat", replace: "dog", wholeWord: true)]
        model.snippets = [Snippet(trigger: "sig", replacement: "the end")]

        let on = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")
        model.dictationCorrectionsEnabled = false
        let off = await model.dictationPipelineConfiguration().postProcessor.process("teh cat sig")

        #expect(on == "the dog the end")
        #expect(off == "teh cat the end")
        #expect(model.correctionRules.first?.enabled == true)
    }

    @Test("on the Voice style, new line becomes a line break only with spoken punctuation on")
    func spokenPunctuationOnVoice() async {
        let model = makeSwitchModel("dictation-switch-voice")
        let untouched = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")
        model.dictationSpokenPunctuation = true
        let punctuated = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")
        model.dictationSpokenPunctuation = false
        let off = await model.dictationPipelineConfiguration().postProcessor.process("hello new line world")

        #expect(untouched == "hello new line world")
        #expect(punctuated == "hello\nworld")
        #expect(off == "hello new line world")
    }

    @Test("both switches live on their panes, so the pane's Reset covers them")
    func panes() {
        #expect(SettingKey.keysByPane[.corrections]?.contains("dictationCorrectionsEnabled") == true)
        #expect(SettingKey.keysByPane[.dictation]?.contains("dictationSpokenPunctuation") == true)
        #expect(!SettingKey.paneResetSurvivors.contains("dictationCorrectionsEnabled"))
    }
}
