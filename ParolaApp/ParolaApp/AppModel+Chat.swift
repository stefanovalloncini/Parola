import Foundation
import SwiftUI
import ParolaCore

extension AppModel {

    func recordChat(history: [ChatMessage], for entryID: LibraryEntry.ID?) {
        guard let entryID else { return }
        if entryID == selectedEntryID, var transcript = self.transcript {
            transcript.chatHistory = history
            transcript.clearStaleAfterTrim(.chat)
            self.transcript = transcript
        }
        Task { [weak self, library] in
            do {
                try await library.setChatHistory(history, for: entryID)
            } catch {
                self?.noteNotSaved(error, of: entryID)
            }
        }
    }

    /// Adds a turn to the chat its entry holds by now, as the reply can come after the pane closed or another entry opened.
    /// It is shown again once written: an open under way may have read the entry before that.
    func keepChat(_ turn: [ChatMessage], for entryID: LibraryEntry.ID?) {
        guard let entryID else { return }
        showChat(turn, in: entryID)
        Task { [weak self, library] in
            do {
                try await library.mutateTranscript(for: entryID, reindex: false) { $0.addChat(turn) }
            } catch {
                self?.noteNotSaved(error, of: entryID)
            }
            self?.showChat(turn, in: entryID)
        }
    }

    private func showChat(_ turn: [ChatMessage], in entryID: LibraryEntry.ID) {
        guard entryID == selectedEntryID, var shown = transcript else { return }
        if shown.addChat(turn) { transcript = shown }
    }

    /// Opens the newest entry and summarises it; a take keeps recording on its own page meanwhile.
    func summarizeLatestEntry(options: SummaryOptions? = nil) {
        introduction.defer()
        guard features.isEnabled(.ai) else { return }
        Task { [weak self, library] in
            guard let self, let latest = await library.list().first else { return }
            do { try await self.openEntry(latest.id) } catch { return }
            self.summariseTranscript(options: options)
        }
    }

    /// The saved summary options with the given fields overridden, for a bridge caller that sends only what changed.
    func mergedSummaryOptions(overriding raw: [String: AutomationValue]) throws -> SummaryOptions {
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(settings.summaryOptions)) as? [String: Any] else {
            throw AutomationError.invalidArgs(field: "options", reason: "could not encode the saved summary options")
        }
        var merged = base
        for (key, value) in raw {
            if case .null = value {
                merged.removeValue(forKey: key)
            } else {
                merged[key] = value.jsonObject
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              let decoded = try? JSONDecoder().decode(SummaryOptions.self, from: data) else {
            throw AutomationError.invalidArgs(field: "options", reason: "could not decode SummaryOptions from the given fields")
        }
        return decoded
    }
}

private extension Transcript {
    /// Adds the messages it doesn't hold yet; false when it holds them all.
    @discardableResult
    mutating func addChat(_ messages: [ChatMessage]) -> Bool {
        let known = Set((chatHistory ?? []).map(\.id))
        let new = messages.filter { !known.contains($0.id) }
        guard !new.isEmpty else { return false }
        chatHistory = (chatHistory ?? []) + new
        clearStaleAfterTrim(.chat)
        return true
    }
}
