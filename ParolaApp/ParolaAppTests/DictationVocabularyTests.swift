import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("Dictation vocabulary from corrections")
struct DictationVocabularyTests {
    private func makeModel(_ dictationModel: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-vocabulary"))
        model.dictationModelRaw = dictationModel
        model.initialPrompt = "Marco"
        model.correctionRules = [CorrectionRule(from: "q three", to: "Q3"), CorrectionRule(from: "off", to: "Gone", enabled: false)]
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
        off.dictationCorrectionsEnabled = false
        #expect(off.dictationPipelineConfiguration().initialPrompt == "Marco")
    }
}
