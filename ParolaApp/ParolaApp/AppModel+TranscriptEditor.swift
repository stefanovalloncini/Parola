import Foundation
import ParolaCore

extension AppModel {
    var canEditTranscriptText: Bool {
        transcriptEditorEnabled && selectedEntryID != nil && hasTranscript && !transcriptIsEmpty && !keyWindowIsViewer
            && transcriptEditLockReason == nil
    }

    var transcriptEditLockReason: String? {
        guard let entryID = selectedEntryID, retranscribeRequest?.entryID == entryID else { return nil }
        return String(localized: "You can edit once Transcribe Again finishes.")
    }

    func setEditingTranscriptText(_ editing: Bool) {
        guard editing else {
            isEditingTranscriptText = false
            return
        }
        guard canEditTranscriptText else { return }
        if transcriptDisplayMode != .transcript || transcriptPaneMode != .transcript { showTranscriptLayout(.transcript) }
        isEditingTranscriptText = true
    }

    var transcriptChecksSpelling: Bool {
        get { transcriptSpellingChoice ?? defaults.bool(forKey: TranscriptEditorTextView.spellCheckKey) }
        set {
            transcriptSpellingChoice = newValue
            defaults.set(newValue, forKey: TranscriptEditorTextView.spellCheckKey)
        }
    }

    func flushTranscriptText() {
        transcriptTextFlush?.run()
    }

    @discardableResult
    func commitTranscriptText(
        entryID: LibraryEntry.ID?, runs: [TranscriptTextRun], layout: TranscriptParagraphBuilder.Options, actionName: String
    ) -> TranscriptTextReconcile.Outcome? {
        guard entryID == selectedEntryID, var t = transcript,
              let outcome = TranscriptTextReconcile.apply(segments: t.segments, runs: runs, layout: layout) else { return nil }
        t.segments = outcome.segments
        t.updateTranslations { translation in
            var translation = outcome.remaps.reduce(translation) { $1.translation($0) ?? $0 }
            for id in outcome.retextedIDs { translation.segments[id] = nil }
            return translation
        }
        let favorites = favoriteSegmentIDs
        let notes = segmentNotesByID
        if let current = currentSegmentID, !outcome.segments.contains(where: { $0.id == current }) { currentSegmentID = nil }
        applyTranscriptEdit(
            t,
            actionName: actionName,
            favorites: (favorites, outcome.remaps.reduce(favorites) { $1.favorites($0) }),
            notes: (notes, outcome.remaps.reduce(notes) { $1.notes($0) })
        )
        return outcome
    }
}

struct TranscriptTextFlush {
    let owner: ObjectIdentifier
    let run: @MainActor () -> Void
}
