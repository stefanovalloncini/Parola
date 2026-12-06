import Foundation

extension AppModel {
    var canEditTranscriptText: Bool {
        transcriptEditorEnabled && selectedEntryID != nil && hasTranscript && !transcriptIsEmpty && !keyWindowIsViewer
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
}
