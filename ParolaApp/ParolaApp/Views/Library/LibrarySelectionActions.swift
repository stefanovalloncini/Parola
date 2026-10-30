import SwiftUI
import ParolaCore

/// What a selection of two or more entries can do all at once, in the right-click menu and in the page header.
struct LibrarySelectionActions: View {
    let model: AppModel
    let ids: [LibraryEntry.ID]

    var body: some View {
        if model.destinationsEnabled {
            SendToMenu(model: model, entryIDs: ids)
                .axLeaf("Menu.Selection.SendTo")
        }
        if model.features.isEnabled(.batch) {
            Button("Transcribe Again") { model.askToTranscribeEntriesAgain(ids) }
                .axLeaf("Menu.Selection.TranscribeAgain")
        }
        if model.features.isEnabled(.ai) {
            Button("Generate AI Titles and Summaries") { model.generateCardMetadata(for: ids) }
                .disabled(!model.isAIAvailable(for: .cardMetadata))
                .axLeaf("Menu.Selection.GenerateCards")
        }
        addLabel
        removeLabel
    }

    private var addLabel: some View {
        Menu("Add Label") {
            ForEach(model.labelsToAdd(to: ids), id: \.self) { label in
                Button(label) { model.addLabel(label, to: ids) }
            }
            Divider()
            Button("New Label…") { model.askForNewLabel(for: ids) }
                .axLeaf("Menu.Selection.NewLabel")
        }
        .axLeaf("Menu.Selection.AddLabel")
    }

    @ViewBuilder
    private var removeLabel: some View {
        let inUse = model.labelsInUse(by: ids)
        if !inUse.isEmpty {
            Menu("Remove Label") {
                ForEach(inUse, id: \.self) { label in
                    Button(label) { model.removeLabel(label, from: ids) }
                }
            }
            .axLeaf("Menu.Selection.RemoveLabel")
        }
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
        var message = String(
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
