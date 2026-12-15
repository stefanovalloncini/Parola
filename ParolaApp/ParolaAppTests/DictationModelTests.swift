import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Dictation model setting")
struct DictationModelTests {
    private static let turbo = "openai_whisper-large-v3_turbo"
    private static let v2 = "nvidia_parakeet-tdt-0.6b-v2"
    private static let v3 = "nvidia_parakeet-tdt-0.6b-v3"
    private static let ultra = "moondream_parakeet-ultra"
    private static let cohere = "cohere_transcribe-2.0-nano"

    private func makeModel(toolbar: String, dictation: String = "") -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictation-model"))
        model.settings.selectedModel = toolbar
        model.settings.dictationModelRaw = dictation
        model.modelResidency.isInstalled = { [turbo = Self.turbo, v2 = Self.v2, v3 = Self.v3] in [turbo, v2, v3].contains($0) }
        return model
    }

    @Test("dictation takes its own model over the toolbar's, and the Parakeet swap follows the winner")
    func ownModelWinsAndTheSwapFollowsIt() {
        let installed: Set<String> = [Self.turbo, Self.v2, Self.v3]

        let unset = makeModel(toolbar: Self.turbo)
        #expect(unset.dictationPickedModel == Self.turbo)
        #expect(unset.dictationPipelineConfiguration().modelName == Self.turbo)

        let own = makeModel(toolbar: Self.turbo, dictation: Self.v2)
        #expect(own.dictationPickedModel == Self.v2)
        #expect(own.dictationPipelineConfiguration().modelName == Self.v2)
        let swapped = ModelCatalog.dictationModel(picked: own.dictationPickedModel, language: "it", isInstalled: { installed.contains($0) })
        #expect(swapped.model == Self.turbo)
        #expect(swapped.replacedParakeet)

        let parakeetToolbar = makeModel(toolbar: Self.v2, dictation: Self.turbo)
        let kept = ModelCatalog.dictationModel(picked: parakeetToolbar.dictationPickedModel, language: "it", isInstalled: { installed.contains($0) })
        #expect(kept.model == Self.turbo)
        #expect(!kept.replacedParakeet)
    }

    @Test("warm-up, release and the pane's warnings read the model dictation resolves to")
    func residencyReadsTheResolvedModel() {
        let model = makeModel(toolbar: Self.turbo)
        #expect(model.dictationPrewarmCandidate() == Self.turbo)
        #expect(model.dictationModelToRelease() == Self.turbo)

        model.settings.dictationEnabled = true
        #expect(model.dictationController.isRunning)
        let epoch = model.modelResidency.warmEpoch
        model.settings.dictationModelRaw = Self.v3
        #expect(model.modelResidency.warmEpoch == epoch + 1, "changing the dictation model warms the new one")
        #expect(model.dictationPrewarmCandidate() == Self.v3)
        model.stopDictation()

        let idle = makeModel(toolbar: Self.turbo, dictation: Self.v2)
        idle.settings.selectedLanguage = "it"
        #expect(idle.dictationPrewarmCandidate() == Self.turbo, "an English-only pick warms the Whisper that will run")
        #expect(idle.dictationModelToRelease() == Self.v2)
        let expected = AppModel.dictationModelWarnings(
            model: Self.v2, useStreaming: idle.settings.useStreaming, language: "it", isInstalled: false, whisperFallbackInstalled: true
        )
        #expect(idle.dictationModelWarnings == expected)
    }

    @Test("with Cohere picked, the dictation languages are those of the model each language runs on")
    func cohereDictationLanguagesFollowTheStandIn() {
        let ultraOnly = makeModel(toolbar: Self.cohere)
        ultraOnly.modelResidency.isInstalled = { [cohere = Self.cohere, ultra = Self.ultra] in [cohere, ultra].contains($0) }
        ultraOnly.appleSpeechLanguageCodes = ["en", "it", "ja"]
        let scope = LanguageChoices.dictationScope(model: ultraOnly)
        #expect(scope.allows("pl"), "Ultra takes Polish")
        #expect(scope.allows("ja"), "Apple Speech, the default with no Whisper, takes Japanese")
        #expect(!scope.allows("ko"), "neither takes Korean")

        let withWhisper = makeModel(toolbar: Self.cohere)
        withWhisper.modelResidency.isInstalled = { [cohere = Self.cohere, turbo = Self.turbo] in [cohere, turbo].contains($0) }
        #expect(LanguageChoices.dictationScope(model: withWhisper).allows("ko"), "turbo takes Korean")
    }

    @Test("a Cohere toolbar dictates on the installed Parakeet, and the pane says why")
    func cohereToolbarDictatesOnParakeet() {
        let model = makeModel(toolbar: Self.cohere)
        model.modelResidency.isInstalled = { [cohere = Self.cohere, ultra = Self.ultra] in [cohere, ultra].contains($0) }

        #expect(model.dictationPrewarmCandidate() == Self.ultra)
        let warnings = model.dictationModelWarnings
        #expect(warnings.first == "Cohere Transcribe 2.0 Nano transcribes files only, so dictation uses Parakeet TDT Ultra.")
        let mentionsStreaming = warnings.contains { $0.contains("doesn't stream") }
        #expect(!mentionsStreaming)
    }
}
