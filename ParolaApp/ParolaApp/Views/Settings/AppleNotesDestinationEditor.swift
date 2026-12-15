import SwiftUI
import ParolaCore

struct AppleNotesDestinationEditor: View {
    @State private var draft: AppleNotesDestination
    let isNew: Bool
    let onSave: (AppleNotesDestination) -> Void
    let onCancel: () -> Void

    init(
        destination: AppleNotesDestination,
        isNew: Bool,
        onSave: @escaping (AppleNotesDestination) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: destination)
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        SheetFrame(title: isNew ? "New Destination" : "Edit Destination", onClose: onCancel) {
            Form {
                SettingsSection("Apple Notes") {
                    SettingRow("Name", description: "What this destination is called in the Send to menu.") {
                        TextField("", text: $draft.name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                            .axLeaf("SendTo.TextField.Name")
                    }
                    SettingRow("Folder", description: "Parola makes the folder in Notes if it isn't there. At the first send, macOS asks whether Parola may control Notes.") {
                        TextField("", text: $draft.folder, prompt: Text(verbatim: AppleNotesDestination.defaultFolder))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                            .axLeaf("SendTo.TextField.NotesFolder")
                    }
                }
                SettingsSection("Note body") {
                    NoteBodyToggles(noteBody: $draft.body)
                }
            }
            .formStyle(.grouped)
        } footer: {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("SendTo.Button.CancelEdit")
                Button("Save", action: save)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .axLeaf("SendTo.Button.Save")
            }
        }
        .sheetSize(width: 560, minHeight: 420, maxHeight: 600)
        .footerHasCancel()
    }

    private func save() {
        var cleaned = draft
        let folder = draft.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.folder = folder.isEmpty ? AppleNotesDestination.defaultFolder : folder
        onSave(cleaned)
    }
}
