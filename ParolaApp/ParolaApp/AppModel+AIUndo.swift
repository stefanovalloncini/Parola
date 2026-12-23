import Foundation
import ParolaCore

/// The AI results a transcript carries, kept so that clearing or replacing them can be undone.
struct AIResultsSnapshot: Sendable {
    enum Field: Sendable {
        case summary, chapters, actionItems
    }

    let summary: Summary?
    let chapters: [Chapter]?
    let actionItems: [ActionItem]?
    let stale: Set<TrimStalePart>

    init(_ transcript: Transcript) {
        summary = transcript.summary
        chapters = transcript.chapters ?? transcript.summary?.chapters
        actionItems = transcript.actionItems
        stale = Set(transcript.staleAfterTrim ?? [])
    }

    /// Puts back the marks of the parts `fields` restores, as they were.
    func restoreStaleMarks(_ fields: Set<Field>, in transcript: inout Transcript) {
        if fields.contains(.summary) { transcript.setStaleAfterTrim(.summary, stale.contains(.summary)) }
        if fields.contains(.actionItems) { transcript.setStaleAfterTrim(.actionItems, stale.contains(.actionItems)) }
    }
}

extension AppModel {
    var aiResultsSnapshot: AIResultsSnapshot? {
        transcript.map(AIResultsSnapshot.init)
    }

    /// Registers the undo for a clear or a replacing run: it puts `fields` back as `before` held them, and redo swaps again.
    func registerAIResultsUndo(_ actionName: String, fields: Set<AIResultsSnapshot.Field>, before: AIResultsSnapshot) {
        let entryID = selectedEntryID
        let artifacts = derivedArtifactsGeneration
        registerUndoStep(actionName: actionName) { model in
            guard model.isOnScreen(entryID, askedAt: artifacts), let after = model.aiResultsSnapshot else { return }
            guard model.restoreAIResults(before, fields: fields) else { return }
            model.registerAIResultsUndo(actionName, fields: fields, before: after)
        }
    }

    private func restoreAIResults(_ snapshot: AIResultsSnapshot, fields: Set<AIResultsSnapshot.Field>) -> Bool {
        if let id = selectedEntryID, entryTrims.isBusy(id) { return false }
        guard var restored = transcript else { return false }
        if fields.contains(.summary) { restored.summary = snapshot.summary }
        if fields.contains(.chapters) { restored.chapters = snapshot.chapters }
        if fields.contains(.actionItems) { restored.actionItems = snapshot.actionItems }
        if let chapters = restored.chapters { restored.summary?.chapters = chapters }
        snapshot.restoreStaleMarks(fields, in: &restored)
        transcript = restored
        actionItems = restored.actionItems ?? []
        adoptSavedChapters()
        guard let entryID = selectedEntryID else { return true }
        let saved = restored
        Task { [weak self, library] in
            do {
                try await library.mutateTranscript(for: entryID) { stored in
                    if fields.contains(.summary) { stored.summary = saved.summary }
                    if fields.contains(.chapters) { stored.chapters = saved.chapters }
                    if fields.contains(.actionItems) { stored.actionItems = saved.actionItems }
                    if let chapters = stored.chapters { stored.summary?.chapters = chapters }
                    snapshot.restoreStaleMarks(fields, in: &stored)
                }
            } catch {
                ParolaLog.error(.library, "restored AI results could not be saved to the library", [.error: .error(error)])
                self?.noteNotSaved(error, of: entryID)
            }
        }
        return true
    }
}
