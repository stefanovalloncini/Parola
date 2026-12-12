import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Dictation vocabulary from the word list")
struct DictationVocabularyTests {
    private func makeModel(_ dictationModel: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-vocabulary"))
        model.settings.dictationModelRaw = dictationModel
        model.settings.initialPrompt = "Marco"
        model.ruleLists.wordRules = [
            FindReplaceRule(find: "q three", replace: "Q3", wholeWord: true, appliesTo: .dictation),
            FindReplaceRule(find: "off", replace: "Gone", enabled: false, appliesTo: .dictation),
            FindReplaceRule(find: "ios", replace: "iOS", appliesTo: .transcripts, starred: true),
        ]
        return model
    }

    @Test("a model that takes a prompt hears the corrections' written forms after the vocabulary")
    func whisperHearsCorrections() {
        let model = makeModel("openai_whisper-large-v3_turbo")
        #expect(model.dictationPipelineConfiguration().initialPrompt == "Marco, Q3")
        #expect(model.pressedPipelineConfiguration().initialPrompt == "Marco, Q3")
        #expect(model.dictationInitialPrompt(language: nil) == "Marco, Q3")
    }

    @Test("an engine without a prompt, or corrections turned off, keeps the vocabulary as it was")
    func othersKeepTheVocabulary() {
        let parakeet = makeModel("nvidia_parakeet-tdt-0.6b-v3")
        #expect(parakeet.dictationPipelineConfiguration().initialPrompt == "Marco")
        let off = makeModel("openai_whisper-large-v3_turbo")
        off.settings.dictationCorrectionsEnabled = false
        #expect(off.dictationPipelineConfiguration().initialPrompt == "Marco")
    }

    @Test("names from the field around the cursor follow the vocabulary, and only while the switch is on")
    func fieldWordsReachThePress() async {
        let model = makeModel("openai_whisper-large-v3_turbo")
        model.settings.dictationCorrectionsEnabled = false
        model.fieldTextSource = FieldSource(field: DictationFieldText(before: "Lunch with Giulia and marco at ", after: ""))
        #expect(await model.pressedPipelineOnChosenInput().initialPrompt == "Marco, Giulia")
        model.settings.dictationContextField = false
        #expect(await model.pressedPipelineOnChosenInput().initialPrompt == "Marco")
    }
}

private struct FieldSource: DictationContextSource {
    let field: DictationFieldText?
    func currentSelection() async -> String? { nil }
    func clipboardContents() async -> String? { nil }
    func windowOCR() async -> String? { nil }
    func fieldText() async -> DictationFieldText? { field }
}
