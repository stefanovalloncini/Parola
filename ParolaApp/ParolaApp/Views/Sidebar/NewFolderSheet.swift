import SwiftUI
import ParolaCore

/// New Folder… from a folder menu: the name comes first, so no folder is made until there is one.
struct NewFolderSheet: View {
    let prompt: NewFolderPrompt

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let clash = model.newFolderNameClash(name, under: prompt.parentID)
        return SheetFrame(title: prompt.parentID == nil ? "New Folder" : "New Subfolder", onClose: cancel) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                TextField("Folder name", text: $name)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .fieldChrome(focused: fieldFocused)
                    .onSubmit(create)
                    .axLeaf("TextField.FolderName")
                if let clash {
                    Text(verbatim: clash)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Text.NameTaken")
                }
            }
            .padding(DS.Spacing.regular)
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: DS.Spacing.small)
                Button("Cancel", action: cancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("Button.Cancel")
                Button("Create", action: create)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(LibraryFolder.cleanedName(name).isEmpty || clash != nil)
                    .axLeaf("Button.Create")
            }
        }
        .sheetSize(width: 380, minHeight: 0)
        .footerHasCancel()
        .onAppear { fieldFocused = true }
        .axBranch("NewFolder")
    }

    private func create() {
        model.createPromptedFolder(named: name, for: prompt)
    }

    private func cancel() {
        model.cancelNewFolderPrompt(prompt)
    }
}
