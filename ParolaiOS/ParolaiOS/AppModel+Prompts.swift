import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    /// A prompt or the chapters being written, for one transcript at a time.
    struct RunningPrompt {
        let entryID: LibraryEntry.ID
        let name: String
        let task: Task<Void, Never>
    }

    var isRunningPrompt: Bool { runningPrompt != nil }

    func runPrompt(_ prompt: Prompt, on transcript: Transcript, of entryID: LibraryEntry.ID) {
        write(prompt.displayName(), for: entryID) {
            let answer = try await PromptRunner.answer(prompt, on: transcript, budget: .onDevice) {
                try await LanguageModelFactory.makeOnDevice(instructions: $0)
            }
            return (answer.text, answer.unsaid)
        }
    }

    func generateYouTubeChapters(for transcript: Transcript, of entryID: LibraryEntry.ID) {
        write(String(localized: "YouTube Chapters"), for: entryID) {
            let model = try await LanguageModelFactory.makeOnDevice()
            return (try await YouTubeChapters.generate(for: transcript, model: model, budget: .onDevice), [])
        }
    }

    func stopPrompt() {
        runningPrompt?.task.cancel()
        runningPrompt = nil
    }

    private func write(
        _ name: String, for entryID: LibraryEntry.ID, answer: @escaping () async throws -> (text: String, unsaid: [String])
    ) {
        guard !isRunningPrompt else { return }
        promptOutput = nil
        let task = Task { [weak self] in
            let time = BackgroundTime(named: "Prompt")
            defer { time.end() }
            let result: Result<(text: String, unsaid: [String]), any Error>
            do { result = .success(try await answer()) } catch { result = .failure(error) }
            // Stop has let go of this run already, and another may be going.
            guard let self, !Task.isCancelled else { return }
            runningPrompt = nil
            switch result {
            case .success(let written):
                promptOutput = PromptOutput(entryID: entryID, promptName: name, text: written.text, unsaid: written.unsaid)
            case .failure(let error):
                lastError = FailureText.message(for: error)
            }
        }
        runningPrompt = RunningPrompt(entryID: entryID, name: name, task: task)
    }
}
