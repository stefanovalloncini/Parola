import SwiftUI
import ParolaCore

/// What a selection of two or more entries can do all at once, in the page header's More.
struct LibrarySelectionActions: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        Group {
            LibraryLabelsMenu(model: model, ids: ids)
            if model.destinationsEnabled {
                SendToMenu(model: model, entryIDs: ids, symbol: "paperplane")
                    .axLeaf("Menu.Selection.SendTo")
            }
            LibraryRedoActions(model: model, ids: ids)
        }
        .menuIcons()
    }
}

/// Running the entries through a model again: the transcript, or the AI title and card summary.
struct LibraryRedoActions: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        let batch = model.features.isEnabled(.batch)
        let ai = model.features.isEnabled(.ai)
        if batch || ai {
            Divider()
        }
        if batch {
            Button("Transcribe Again", systemImage: "arrow.clockwise") { model.askToTranscribeEntriesAgain(ids) }
                .disabled(!ids.contains { model.libraryEntry(id: $0).map(AppModel.hasStoredAudio) ?? false })
                .axLeaf("Menu.Selection.TranscribeAgain")
        }
        if ai {
            Button(ids.count == 1 ? "Generate AI Title and Summary" : "Generate AI Titles and Summaries", systemImage: "sparkles") {
                model.generateCardMetadata(for: ids)
            }
            .disabled(!model.isAIAvailable(for: .cardMetadata))
            .axLeaf("Menu.Selection.GenerateCards")
        }
    }
}

/// A label is checked when every entry carries it; choosing it adds it to all, or takes it off when all carry it.
struct LibraryLabelsMenu: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        Menu("Labels", systemImage: "tag") {
            let known = model.allKnownLabels
            let missing = Set(model.labelsToAdd(to: ids))
            ForEach(known, id: \.self) { label in
                Toggle(isOn: Binding(
                    get: { !missing.contains(label) },
                    set: { on in
                        if on { model.addLabel(label, to: ids) } else { model.removeLabel(label, from: ids) }
                    }
                )) {
                    Text(verbatim: label)
                }
            }
            if !known.isEmpty { Divider() }
            Button("New Label…") { model.askForNewLabel(for: ids) }
                .axLeaf("Menu.Selection.NewLabel")
        }
        .axLeaf("Menu.Selection.Labels")
    }
}

/// The alerts the selection's actions raise: the count-and-model question before a bulk re-run, and the name of a new label.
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
        if ask.skipped > 0 {
            message += "\n\n" + String(localized: "\(ask.skipped) skipped for having no audio")
        }
        return message
    }
}

extension View {
    func librarySelectionAlerts() -> some View {
        modifier(LibrarySelectionAlerts())
    }
}
