import Foundation
import ParolaCore
import ParolaDictation

/// Gets the model a take is for ready while the person speaks, so a take waits for the answer and not for a load.
@MainActor
enum DictationCleanupWarmUp {
    /// For a take in `styleID`, once its app is known.
    static func start(styleID: String, appName: String?, on model: AppModel) {
        guard styleID != DictationModePreset.voiceID, let prompt = model.dictationPrompt(id: styleID) else { return }
        let named = prompt.naming(language: model.dictationBaseLanguage())
        start(PromptDictationProcessor(defaultPrompt: named).contextualizing(named, with: appName, context: .empty).instructions, on: model)
    }

    /// Only for a model on this Mac that fits in memory beside the speech model.
    static func start(
        _ instructions: String = LanguageModelFactory.defaultInstructions, for task: LanguageModelTask = .dictationCleanup, on model: AppModel
    ) {
        let choice = model.resolvedLanguageModelChoice(for: task)
        guard !choice.isRemote, model.activeSideEffects.contains(.dictationHotkey) else { return }
        let speechModel = ModelCatalog.dictationModel(picked: model.dictationPickedModel, language: model.dictationBaseLanguage()).model
        let residency = model.modelResidency
        let localModels = model.localModels
        let memory = model.physicalMemoryBytes
        Task {
            let speechModels = Set(await residency.residentModelNames()).union([speechModel])
            switch choice {
            case .onDevice: await LanguageModelWarmUp.onDevice(instructions: instructions)
            case .localModel(let id): await localModels.prepare(id: id, beside: Array(speechModels))
            case .ollama(let endpoint, let name):
                await LanguageModelWarmUp.ollama(name, endpoint: endpoint) { bytes in
                    LocalLanguageModels.hasRoomAhead(for: bytes * 3, beside: Array(speechModels), memory: memory)
                }
            case .cloud, .custom: break
            }
        }
    }
}
