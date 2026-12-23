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
            let model = ModelCatalog.dictationModel(picked: settings.modelName, language: settings.runLanguage).model
            return TranscriptionOptions(
                model: model,
                language: settings.runLanguage,
                initialPrompt: self?.dictationInitialPrompt(model: model)
            )
        }
        dictation.processText = { [weak self] in
            let language = self?.settings.runLanguage
            let rules = self?.dictationWordRules ?? []
            let hits = self?.wordRuleHits
            let snippets = self?.snippets ?? []
            return { await DictationText.process($0, language: language, words: rules, hits: hits, snippets: snippets) }
        }
        dictation.saveText = { [weak self] in await self?.saveDictation($0, heard: $1) }
        #if PAROLA_KEYBOARD
        DictationPerformer.open = { [weak self] in await self?.dictation.open() }
        #endif
        dictation.resetStaleState()
    }

    /// Stays on this device: unlike a recording it goes through no auto-export rule and gets no generated title.
    func saveDictation(_ text: String, heard: Transcript) async {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: heard.durationSeconds ?? 0, text: text)],
            language: heard.language, modelName: heard.modelName, durationSeconds: heard.durationSeconds
        )
        do {
            _ = try await library.add(
                transcript: transcript, audioSource: nil, category: .dictation, title: DictationRecord.headline(of: text), source: .microphone
            )
        } catch {
            ParolaLog.error(.library, "a dictation could not be saved to the library", [.error: .error(error)])
            lastError = FailureText.message(for: error)
        }
        refreshLibrary()
    }

    /// The custom vocabulary, then the word list's starred and used replacements, when the dictation model takes a prompt.
    func dictationInitialPrompt(model: String?) -> String? {
        let vocabulary = settings.initialPrompt
        let takesPrompt = model.flatMap { ModelCatalog.staticCapabilities(forID: $0)?.supportsInitialPrompt } == true
        guard takesPrompt else { return vocabulary.isEmpty ? nil : vocabulary }
        return FindReplaceRule.vocabularyPrompt(vocabulary: vocabulary, rules: dictationWordRules)
    }
}
