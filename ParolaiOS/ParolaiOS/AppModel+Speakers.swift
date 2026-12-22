import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    /// Renames in what the library holds, not in the page's copy, which can lack a summary or a chat saved since; returns the result.
    func applySpeakerRenames(_ renames: [String: String], on transcript: Transcript, entryID: LibraryEntry.ID) async -> Transcript {
        let nonEmpty = renames.compactMapValues { name -> String? in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var spelled: [String: String] = [:]
        for (from, to) in nonEmpty {
            spelled[from] = await peopleStore.recordUsage(name: to).name
        }
        let names = spelled
        do {
            return try await library.mutateTranscript(for: entryID) { $0 = $0.renamingSpeakers(names) }
        } catch {
            lastError = FailureText.message(for: error)
            return transcript
        }
    }
}
