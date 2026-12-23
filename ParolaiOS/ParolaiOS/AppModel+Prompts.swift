import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    func runPrompt(_ prompt: Prompt, on transcript: Transcript, of entryID: LibraryEntry.ID) {
        guard !isRunningPrompt else { return }
        isRunningPrompt = true
        promptOutput = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await PromptRunner.answer(prompt, on: transcript, budget: .onDevice) {
                    try await LanguageModelFactory.makeOnDevice(instructions: $0)
                }
                promptOutput = PromptOutput(entryID: entryID, promptName: prompt.displayName(), text: answer.text, unsaid: answer.unsaid)
            } catch {
                lastError = FailureText.message(for: error)
            }
            isRunningPrompt = false
        }
    }

    func generateYouTubeChapters(for transcript: Transcript, of entryID: LibraryEntry.ID) {
        guard !isRunningPrompt else { return }
        isRunningPrompt = true
        promptOutput = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let model = try await LanguageModelFactory.makeOnDevice()
                let result = try await YouTubeChapters.generate(for: transcript, model: model, budget: .onDevice)
                promptOutput = PromptOutput(entryID: entryID, promptName: String(localized: "YouTube Chapters"), text: result)
            } catch {
                lastError = FailureText.message(for: error)
            }
            isRunningPrompt = false
        }
    }
}
