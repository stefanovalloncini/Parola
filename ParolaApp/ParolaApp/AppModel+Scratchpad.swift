import Foundation
import ParolaCore
import ParolaDictation

extension AppModel {
    /// Starts a take whose text goes into the Scratchpad and onto the clipboard, not into the app in front. Pressed while that take listens, it stops it.
    func toggleScratchpadDictation() {
        guard let scratchpad else { return }
        if scratchpad.isRecording {
            if case .listening = dictationState { stopDictationFromIntent() }
            return
        }
        guard features.isEnabled(.dictation), !dictationController.hasTakeInFlight else { return }
        scratchpadTakeArmed = true
        scratchpad.isRecording = true
        startDictationFromIntent()
    }

    func scratchpadTakeEnded() {
        scratchpadTakeArmed = false
        scratchpad?.isRecording = false
    }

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
