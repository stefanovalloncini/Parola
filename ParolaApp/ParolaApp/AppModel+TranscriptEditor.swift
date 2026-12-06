import Foundation

extension AppModel {
    /// The open entry has text to edit in the main window.
    var canEditTranscriptText: Bool {
        transcriptEditorEnabled && selectedEntryID != nil && hasTranscript && !transcriptIsEmpty && !keyWindowIsViewer
    }

    /// Turns edit mode on in Paragraphs, bringing Paragraphs forward first, or turns it off.
    func setEditingTranscriptText(_ editing: Bool) {
        guard editing else {
            isEditingTranscriptText = false
            return
        }
        guard canEditTranscriptText else { return }
        if transcriptDisplayMode != .transcript || transcriptPaneMode != .transcript { showTranscriptLayout(.transcript) }
        isEditingTranscriptText = true
    }
}
