import SwiftUI
import ParolaCore

/// Edit Folder…: its name, its colour and its symbol, shown together on a preview of the folder's tile.
struct FolderEditSheet: View {
    let folderID: UUID

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var tint: LibraryTint?
    @State private var symbol = FolderSymbol.plain
    @State private var changedTint = false
    @State private var changedSymbol = false
    @State private var loaded = false
    @FocusState private var fieldFocused: Bool

    private static let symbolColumns = Array(repeating: GridItem(.fixed(32), spacing: DS.Spacing.tight), count: 10)

    var body: some View {
        let clash = model.folderNameClash(name, renaming: folderID)
        return SheetFrame(title: "Edit Folder", onClose: cancel) {
            VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                HStack(spacing: DS.Spacing.regular) {
                    FolderTile(symbol: symbol, tint: tint, side: 40)
                    TextField("Folder name", text: $name)
                        .textFieldStyle(.plain)
                        .focused($fieldFocused)
                        .fieldChrome(focused: fieldFocused)
                        .onSubmit(done)
                        .axLeaf("TextField.FolderName")
                }
                if let clash {
                    Text(verbatim: clash)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .axLeaf("Text.NameTaken")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    SectionCaption("Color")
                    colours
                }
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    SectionCaption("Symbol")
                    symbols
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
                Button("Done", action: done)
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(clash != nil)
                    .axLeaf("Button.Done")
            }
        }
        .sheetSize(width: 440, minHeight: 0)
        .footerHasCancel()
        .onAppear(perform: load)
        .axBranch("EditFolder")
    }

    private var colours: some View {
        HStack(spacing: DS.Spacing.small) {
            swatch(nil)
            ForEach(LibraryTint.allCases) { swatch($0) }
        }
    }

    private func swatch(_ choice: LibraryTint?) -> some View {
        let chosen = tint == choice
        return Button { tint = choice; changedTint = true } label: {
            Circle()
                .fill(choice?.color ?? DS.Palette.subtleFill)
                .frame(width: 20, height: 20)
                .overlay {
                    if choice == nil {
                        Image(systemName: "slash.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(DS.Color.secondaryText)
                    }
                }
                .padding(3)
                .overlay {
                    Circle().strokeBorder(chosen ? DS.Color.primaryText.opacity(0.55) : .clear, lineWidth: 2)
                }
                .contentShape(Circle())
        }
        .buttonStyle(QuietButtonStyle(reach: CGSize(width: 2, height: 2), isChosen: chosen))
        .help(choice.map { Text($0.name) } ?? Text("No Color"))
        .accessibilityLabel(choice.map { Text($0.name) } ?? Text("No Color"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .axLeaf("Swatch.\(choice?.rawValue ?? "none")")
    }

    private var symbols: some View {
        LazyVGrid(columns: Self.symbolColumns, alignment: .leading, spacing: DS.Spacing.tight) {
            ForEach(FolderSymbol.choices, id: \.self) { choice in
                let chosen = symbol == choice
                Button { symbol = choice; changedSymbol = true } label: {
                    Image(systemName: choice)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chosen ? (tint?.color ?? DS.Color.accent) : DS.Color.secondaryText)
                        .frame(width: 32, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                .fill(chosen ? (tint?.color ?? DS.Color.accent).opacity(0.16) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle(reach: .zero, isChosen: chosen))
                .help(Text(verbatim: FolderSymbol.name(of: choice)))
                .accessibilityLabel(Text(verbatim: FolderSymbol.name(of: choice)))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .axLeaf("Symbol.\(choice)")
            }
        }
    }

    private func load() {
        guard !loaded, let folder = model.libraryFolders.folder(id: folderID) else { return }
        loaded = true
        name = folder.name
        tint = folder.tint
        symbol = folder.symbolName
        fieldFocused = true
    }

    private func done() {
        model.applyFolderEdit(
            folderID, name: name,
            color: changedTint ? .set(tint) : .keep,
            symbol: changedSymbol ? .set(symbol) : .keep
        )
    }

    private func cancel() {
        model.folderEditor = nil
    }
}
