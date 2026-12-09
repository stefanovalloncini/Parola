import SwiftUI
import ParolaCore

/// What a selection of two or more entries can do all at once, in the page header's More.
struct LibrarySelectionActions: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        LibraryRowItemGroups(
            groups: LibraryRowItem.selectionGroups(model: model),
            actions: LibraryRowActions(model: model, entries: ids.compactMap { model.libraryEntry(id: $0) })
        )
    }
}

/// The alerts the selection's actions raise, each asked once for the whole selection.
struct LibrarySelectionAlerts: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var labelDraft = ""

    func body(content: Content) -> some View {
        @Bindable var model = model
        return content
            .alert(
                Self.retranscribeTitle(for: model.pendingBulkRetranscribe),
                isPresented: Binding(
                    get: { model.pendingBulkRetranscribe != nil },
                    set: { if !$0 { model.pendingBulkRetranscribe = nil } }
                ),
                presenting: model.pendingBulkRetranscribe
            ) { _ in
                Button("Cancel", role: .cancel) { model.pendingBulkRetranscribe = nil }
                    .axLeaf("Alert.Button.BulkRetranscribeCancel")
                Button("Transcribe Again") { model.confirmTranscribeEntriesAgain() }
                    .axLeaf("Alert.Button.BulkRetranscribeConfirm")
            } message: { ask in
                Text(verbatim: Self.retranscribeMessage(for: ask))
            }
            .alert(
                Self.audioDeletionTitle(for: model.pendingBulkAudioDeletion),
                isPresented: Binding(
                    get: { model.pendingBulkAudioDeletion != nil },
                    set: { if !$0 { model.pendingBulkAudioDeletion = nil } }
                ),
                presenting: model.pendingBulkAudioDeletion
            ) { _ in
                Button("Cancel", role: .cancel) { model.pendingBulkAudioDeletion = nil }
                    .keyboardShortcut(.defaultAction)
                    .axLeaf("Alert.Button.BulkDeleteAudioCancel")
                Button("Delete Audio", role: .destructive) { model.confirmDeleteAudioOfEntries() }
                    .axLeaf("Alert.Button.BulkDeleteAudioConfirm")
            } message: { ask in
                Text(verbatim: Self.audioDeletionMessage(for: ask))
            }
            .alert(
                "New label",
                isPresented: Binding(
                    get: { model.pendingNewLabelEntryIDs != nil },
                    set: { if !$0 { model.pendingNewLabelEntryIDs = nil } }
                )
            ) {
                TextField("Label", text: $labelDraft)
                Button("Cancel", role: .cancel) { finishLabel(adding: false) }
                    .axLeaf("Alert.Button.NewLabelCancel")
                Button("Add") { finishLabel(adding: true) }
                    .disabled(labelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .axLeaf("Alert.Button.NewLabelAdd")
            } message: {
                Text("It goes on every selected entry.")
            }
    }

    private func finishLabel(adding: Bool) {
        if adding, let ids = model.pendingNewLabelEntryIDs { model.addLabel(labelDraft, to: ids) }
        labelDraft = ""
        model.pendingNewLabelEntryIDs = nil
    }

    static func retranscribeTitle(for ask: BulkRetranscribeAsk?) -> String {
        guard let ask else { return "" }
        return String(localized: "Transcribe \(ask.entryIDs.count) recordings again?")
    }

    static func retranscribeMessage(for ask: BulkRetranscribeAsk) -> String {
        var message = ask.entryIDs.count == 1
            ? String(
                localized: "It runs in Activity, with \(ask.modelLabel) and your current Settings. The transcript is replaced, and its summary, chapters, action items, favorites, notes, translation, chat and speaker assignments are removed."
            )
            : String(
                localized: "They run one after the other in Activity, with \(ask.modelLabel) and your current Settings. Each transcript is replaced, and its summary, chapters, action items, favorites, notes, translation, chat and speaker assignments are removed."
            )
        message += "\n\n" + (ask.entryIDs.count == 1
            ? ContentSheetsModifier.keptNote()
            : String(localized: "Each current transcript is kept, so you can compare the two afterwards and keep either one."))
        if ask.fromTracks {
            message += "\n\n" + (ask.entryIDs.count == 1
                ? ContentSheetsModifier.fromTracksNote()
                : String(localized: "Those made from one file per speaker run on the mixed audio, so the speaker names from their files aren't kept."))
        }
        if ask.skipped > 0 {
            message += "\n\n" + String(localized: "\(ask.skipped) skipped for having no audio")
        }
        return message
    }

    static func audioDeletionTitle(for ask: BulkAudioDeletionAsk?) -> String {
        guard let ask else { return "" }
        return String(localized: "Delete the audio of \(ask.entryIDs.count) transcripts?")
    }

    static func audioDeletionMessage(for ask: BulkAudioDeletionAsk) -> String {
        let frees = String(localized: "This frees \(AppFormat.byteSize(ask.bytes)) of disk space.")
        let deleted = ask.entryIDs.count == 1
            ? ContentSheetsModifier.audioDeletionMessage()
            : String(localized: "The audio files are deleted from your library, with their videos if they have any, and can't be brought back. The transcripts stay, but they can't be played or transcribed again.")
        var message = frees + " " + deleted
        if ask.skipped > 0 {
            message += "\n\n" + String(localized: "\(ask.skipped) transcripts will be skipped: they have no audio, or Parola still needs it.")
        }
        return message
    }
}

extension View {
    func librarySelectionAlerts() -> some View {
        modifier(LibrarySelectionAlerts())
    }
}
