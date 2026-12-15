import SwiftUI
import ParolaCore

struct BearDestinationEditor: View {
    @State private var draft: BearDestination
    let isNew: Bool
    let onSave: (BearDestination) -> Void
    let onCancel: () -> Void

    init(
        destination: BearDestination,
        isNew: Bool,
        onSave: @escaping (BearDestination) -> Void,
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
                SettingsSection("Bear") {
                    SettingRow("Name", description: "What this destination is called in the Send to menu.") {
                        TextField("", text: $draft.name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                            .axLeaf("SendTo.TextField.Name")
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
                Button("Save") { onSave(draft) }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .axLeaf("SendTo.Button.Save")
            }
        }
        .sheetSize(width: 560, minHeight: 380, maxHeight: 560)
        .footerHasCancel()
    }
}
