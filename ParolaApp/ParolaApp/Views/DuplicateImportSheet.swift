import SwiftUI
import ParolaCore

struct DuplicateImportSheet: View {
    @Environment(AppModel.self) private var model
    let pending: DuplicateImport
    @State private var remember = false

    var body: some View {
        SheetFrame(
            title: "Already in your library",
            onClose: { model.dismissDuplicateImport() },
            content: { contentBody },
            footer: { footerBody }
        )
        .sheetDescription(
            Text("\(pending.fileURL.lastPathComponent) matches a transcript you already have."),
            leaf: "Duplicate.Text.Summary"
        )
        .sheetSize(width: 480, minHeight: 200, maxHeight: 480)
        .footerHasCancel()
        .axBranch("Duplicate")
    }

    private var contentBody: some View {
        SettingsForm {
            Section {
                if let model = LibraryEntryDisplay.modelName(raw: pending.modelName) {
                    detail("Model", model)
                }
                detail("Added", AppFormat.dateAndTime(pending.createdAt))
                if let seconds = pending.durationSeconds, seconds > 0 {
                    detail("Length", Timecode.format(seconds))
                }
            } header: {
                Text(verbatim: pending.entryTitle)
                    .lineLimit(2)
                    .axLeaf("Duplicate.Text.Title")
            }
            SettingsSection {
                Toggle("Remember this choice", isOn: $remember)
                    .axLeaf("Duplicate.Toggle.Remember")
            }
        }
        .sheetForm()
    }

    private func detail(_ label: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .foregroundStyle(DS.Color.primaryText)
                .lineLimit(1)
        } label: {
            Text(label)
        }
    }

    private var footerBody: some View {
        HStack(spacing: DS.Spacing.small) {
            Button("Transcribe Again") { model.transcribeDuplicateAgain(remembering: remember) }
                .sheetSecondaryAction()
                .axLeaf("Duplicate.Button.TranscribeAgain")

            Spacer(minLength: DS.Spacing.small)

            Button("Cancel") { model.dismissDuplicateImport() }
                .sheetSecondaryAction()
                .keyboardShortcut(.cancelAction)
                .axLeaf("Duplicate.Button.Cancel")

            Button("Open Existing") { model.openExistingDuplicate(remembering: remember) }
                .sheetPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .axLeaf("Duplicate.Button.OpenExisting")
        }
    }
}
