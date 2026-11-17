import Foundation
import ParolaCore
import ParolaDictation
import UIKit

extension AppModel {
    func configureDictation() {
        dictation.isTakeInProgress = { [weak self] in self?.coordinator.hasTake ?? false }
        dictation.isPlaybackRunning = { [weak self] in self?.playback.isOutputActive ?? false }
        dictation.endLiveCaptions = { [weak self] in await self?.endLiveCaptions() }
        dictation.reportRefusal = { [weak self] in self?.lastError = $0 }
        dictation.onEnded = { [weak self] in
            guard UIApplication.shared.applicationState == .background else { return }
            Task { await self?.coordinator.releaseModelsInBackground() }
        }
        dictation.options = { [weak self] in
            guard let settings = self?.settings else { return TranscriptionOptions() }
            let model = ModelCatalog.dictationModel(picked: settings.modelName, language: settings.language).model
            return TranscriptionOptions(
                model: model,
                language: settings.language,
                initialPrompt: settings.initialPrompt.isEmpty ? nil : settings.initialPrompt
            )
        }
        dictation.processText = { [weak self] in
            let language = self?.settings.language
            let rules = self?.findReplaceRules ?? []
            let snippets = self?.snippets ?? []
            return { await DictationText.process($0, language: language, findReplace: rules, snippets: snippets) }
        }
        dictation.resetStaleState()
    }
}
