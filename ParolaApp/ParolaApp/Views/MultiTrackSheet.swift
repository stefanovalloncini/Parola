import SwiftUI
import ParolaCore

/// One audio or video file per speaker, in, and one transcript, out: the tracks, their speakers, the model and language.
struct MultiTrackSheet: View {
    @Environment(AppModel.self) private var model
    @State private var modelSearch = ""
    @State private var installedOnly = false

    private var rows: [ConversationDraft.Row] { model.conversationDraft?.rows ?? [] }
    private var problem: ConversationTracks.Problem? { model.conversationDraft.map(\.problem) ?? .tooFew }
    private var isStarting: Bool { model.conversationDraft?.isStarting == true }

    /// Every track the sheet takes shows at once, so the list never scrolls a row under its edge.
    private var listHeight: CGFloat {
        max(150, CGFloat(min(rows.count, ConversationTracks.allowed.upperBound)) * MultiTrackRow.height + 2)
    }

    private var reason: String? {
        if let problem { return AppModel.conversationProblemText(problem) }
        return model.conversationDraft?.filesDidNotAnswer == true ? AppModel.conversationFilesDidNotAnswerText() : nil
    }

    var body: some View {
        SheetFrame(
            title: "New Multi-Track Transcript",
            onClose: { model.closeConversationSheet() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(Text("One file per speaker, transcribed into one conversation. Each line is labelled with its file's speaker."))
        .sheetSize(width: 540, minHeight: 420, maxHeight: 680)
        .footerHasCancel()
        .axBranch("MultiTrack")
    }

    private var contentBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.regular) {
            List {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    MultiTrackRow(
                        position: index + 1, row: row, speaker: speaker(row.id),
                        remove: { model.conversationDraft?.rows.removeAll { $0.id == row.id } },
                        canMoveUp: index > 0, canMoveDown: index < rows.count - 1,
                        move: { model.moveConversationTrack(row.id, by: $0) }
                    )
                }
                .onMove { model.conversationDraft?.rows.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(height: listHeight)
            .axLeaf("List.Tracks")
            .overlay {
                if rows.isEmpty {
                    Text("Add one file per speaker.")
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("Text.Empty")
                }
            }
            HStack {
                Button("Add Files…") { model.addConversationFiles() }
                    .disabled(rows.count >= ConversationTracks.allowed.upperBound)
                    .help("Choose more files, one per speaker.")
                    .axLeaf("Button.AddFiles")
                Spacer()
            }
            Grid(alignment: .leading, horizontalSpacing: DS.Spacing.regular, verticalSpacing: DS.Spacing.small) {
                GridRow {
                    Text("Model")
                        .foregroundStyle(DS.Color.secondaryText)
                        .gridColumnAlignment(.trailing)
                    PillPickerButton(
                        icon: DS.Symbol.speechModel,
                        caption: String(localized: "Model"),
                        value: IntakeSummary.modelLabel(for: model),
                        popoverWidth: 400,
                        leaf: "Button.Model"
                    ) {
                        ModelPickerPopover(searchText: $modelSearch, installedOnly: $installedOnly)
                    }
                }
                GridRow {
                    Text("Language")
                        .foregroundStyle(DS.Color.secondaryText)
                    LanguagePickerView(leaf: "Button.Language")
                        .disabled(model.selectedModelCapabilities.supportedLanguages.isEnglishOnly)
                }
            }
            .font(DS.Font.body)
            .controlSize(.small)
            Text("The tracks have to start at the same moment, as a multi-track recorder saves them. They can end at different times.")
                .font(DS.Font.secondary)
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .axLeaf("Text.StartTogether")
        }
        .disabled(isStarting)
        .padding(DS.Spacing.regular)
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            if let reason {
                Text(verbatim: reason)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .axLeaf("Text.Reason")
            }
            Spacer()
            if isStarting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Reading the files…"))
                    .axLeaf("Progress.Reading")
            }
            Button("Cancel") { model.closeConversationSheet() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Button.Cancel")
            Button("Transcribe") { Task { await model.startConversation() } }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || isStarting)
                .help(problem.map { AppModel.conversationProblemText($0) } ?? String(localized: "Transcribe the tracks as one conversation."))
                .axLeaf("Button.Transcribe")
        }
    }

    private func speaker(_ id: ConversationDraft.Row.ID) -> Binding<String> {
        Binding(
            get: { model.conversationDraft?.rows.first { $0.id == id }?.speaker ?? "" },
            set: { name in
                guard let index = model.conversationDraft?.rows.firstIndex(where: { $0.id == id }) else { return }
                model.conversationDraft?.rows[index].speaker = name
            }
        )
    }
}

/// A track: its file, the speaker it is labelled with, and a way to take it out. Dragged to change the order.
private struct MultiTrackRow: View {
    /// The field, its padding and the bordered list's row insets.
    static let height: CGFloat = 36

    let position: Int
    let row: ConversationDraft.Row
    @Binding var speaker: String
    let remove: () -> Void
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(DS.Color.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: row.url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.url.path)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            TextField("Speaker", text: $speaker, prompt: Text("Speaker name"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .accessibilityLabel(Text("Speaker for \(row.url.lastPathComponent)"))
                .axLeaf("Row.Field.Speaker.\(position)")
            Button(action: remove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove this track")
            .accessibilityLabel(Text("Remove \(row.url.lastPathComponent)"))
            .axLeaf("Row.Button.Remove.\(position)")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Track \(position), \(row.url.lastPathComponent)"))
        .menuAccessibility([[
            MenuActionItem(id: "MoveUp", title: Text("Move Up"), isEnabled: { canMoveUp }, perform: { move(-1) }),
            MenuActionItem(id: "MoveDown", title: Text("Move Down"), isEnabled: { canMoveDown }, perform: { move(1) }),
        ]])
    }
}
