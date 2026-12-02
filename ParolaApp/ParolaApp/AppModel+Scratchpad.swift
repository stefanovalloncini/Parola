import Foundation
import ParolaCore
import ParolaDictation

extension AppModel {
    var canSaveScratchpadToHistory: Bool { dictationHistoryIsOn }

    /// Keeps the Scratchpad's text as a History row of its own. Nil while History is off or when there is no text.
    @discardableResult
    func saveScratchpadToHistory(_ text: String) -> UUID? {
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSaveScratchpadToHistory, !kept.isEmpty else { return nil }
        let record = DictationRecord(
            date: Date(), duration: 0, appName: String(localized: "Scratchpad"), rawText: kept, finalText: kept, outcome: .inserted
        )
        dictationHistory.seed([record])
        announce(String(localized: "Saved to History"), priority: .medium)
        return record.id
    }
}
