import SwiftUI
import ParolaCore

/// The folders the user files transcripts in, each one a place of its own. Its body reads the tree and the counts, never the entries.
struct FolderSidebarSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if model.libraryFolders.isEmpty {
                Button { model.newFolder() } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .foregroundStyle(DS.Color.secondaryText)
                }
                .buttonStyle(.plain)
                .axLeaf("Row.NewFolder")
            } else {
                ForEach(model.libraryFolders.children(of: nil)) { folder in
                    FolderNode(folder: folder)
                }
            }
        } header: {
            HStack(spacing: DS.Spacing.tight) {
                Text("Folders")
                Spacer(minLength: 0)
                Button { model.newFolder() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Color.secondaryText)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Folder")
                .accessibilityLabel("New Folder")
                .axLeaf("Button.NewFolder")
            }
        }
    }
}

private struct FolderNode: View {
    let folder: LibraryFolder
    @Environment(AppModel.self) private var model

    var body: some View {
        let children = model.libraryFolders.children(of: folder.id)
        if children.isEmpty {
            FolderRow(folder: folder)
        } else {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(children) { child in
                    FolderNode(folder: child)
                }
            } label: {
                FolderRow(folder: folder)
            }
        }
    }

    private var expanded: Binding<Bool> {
        Binding(
            get: { model.isFolderExpanded(folder.id) },
            set: { model.setFolder(folder.id, expanded: $0) }
        )
    }
}

private struct FolderRow: View {
    let folder: LibraryFolder
    @Environment(AppModel.self) private var model
    @State private var targeted = false
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var isRenaming: Bool { model.renamingFolderID == folder.id }

    var body: some View {
        let count = model.folderCounts[folder.id] ?? 0
        label
            .badge(count)
            .tag(SidebarItem.folder(folder.id))
            .background {
                if targeted {
                    RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                        .fill(DS.Color.accent.opacity(0.22))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -2)
                }
            }
            .contextMenu { FolderRowMenu(model: model, folder: folder) }
            .onDrop(of: FolderDrop.types, delegate: FolderRowDropDelegate(folderID: folder.id, model: model) { targeted = $0 })
            .draggable(dragPayload())
            .springLoadingBehavior(.enabled)
            .accessibilityValue(Text(FolderCopy.spokenValue(count: count, expanded: model.isFolderExpanded(folder.id), hasChildren: !model.libraryFolders.children(of: folder.id).isEmpty)))
            .axLeaf("Row.Folder.\(folder.name)")
    }

    @ViewBuilder
    private var label: some View {
        if isRenaming {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: "folder")
                TextField("Folder name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($editing)
                    .onSubmit(commit)
                    .onExitCommand { model.renamingFolderID = nil }
                    .onAppear {
                        draft = folder.name
                        editing = true
                    }
                    .onChange(of: editing) { _, nowEditing in
                        if !nowEditing, model.folderAlert == nil { commit() }
                    }
                    .onChange(of: model.folderAlert) { _, alert in
                        if alert == nil, isRenaming { editing = true }
                    }
                    .axLeaf("Field.RenameFolder")
            }
        } else {
            Label {
                Text(verbatim: folder.name)
            } icon: {
                Image(systemName: "folder")
            }
        }
    }

    /// Evaluated when the drag starts, which is when the drop rows need to know which folder is moving.
    private func dragPayload() -> FolderDragItem {
        model.draggingFolderID = folder.id
        return FolderDragItem(id: folder.id)
    }

    private func commit() {
        guard isRenaming else { return }
        if model.renameFolder(folder.id, to: draft) { model.renamingFolderID = nil }
    }
}

enum FolderCopy {
    static func spokenValue(count: Int, expanded: Bool, hasChildren: Bool, bundle: Bundle = .main) -> String {
        let transcripts = LibraryListContent.totalsLabel(for: count, bundle: bundle) ?? String(localized: "No transcripts", bundle: bundle)
        guard hasChildren else { return transcripts }
        let state = expanded ? String(localized: "Expanded", bundle: bundle) : String(localized: "Collapsed", bundle: bundle)
        return "\(transcripts), \(state)"
    }
}

/// A folder's right-click: new subfolder inside it, rename, move, delete.
struct FolderRowMenu: View {
    let model: AppModel
    let folder: LibraryFolder

    var body: some View {
        let tree = model.libraryFolders
        Group {
            Button("New Subfolder", systemImage: "folder.badge.plus") { model.newFolder(in: folder.id) }
                .axLeaf("MenuItem.NewSubfolder")
            Button("Rename", systemImage: "pencil") { model.beginFolderRename(folder.id) }
                .axLeaf("MenuItem.RenameFolder")
            Menu("Move to", systemImage: "folder") {
                Button("Top Level", systemImage: "sidebar.left") { model.moveFolder(folder.id, to: nil) }
                    .disabled(folder.parentID == nil)
                FolderTreeMenuItems(
                    tree: tree, parentID: nil, excluded: tree.subtree(of: folder.id), checked: Set([folder.parentID].compactMap { $0 })
                ) { model.moveFolder(folder.id, to: $0) }
            }
            .axLeaf("MenuItem.MoveFolder")
            Divider()
            if (model.folderCounts[folder.id] ?? 0) > 0 {
                Button("Delete Folder…", systemImage: "trash", role: .destructive) { model.requestDeleteFolder(folder.id) }
                    .axLeaf("MenuItem.DeleteFolder")
            } else {
                Button("Delete Folder", systemImage: "trash", role: .destructive) { model.requestDeleteFolder(folder.id) }
                    .axLeaf("MenuItem.DeleteFolder")
            }
        }
        .menuIcons()
    }
}

/// The folder tree as menu items: a folder with subfolders is a submenu whose first item is the folder itself.
/// A checked folder is where the rows already are, so it can't be chosen again.
struct FolderTreeMenuItems: View {
    let tree: LibraryFolderTree
    let parentID: UUID?
    var excluded: Set<UUID> = []
    var checked: Set<UUID> = []
    let choose: (UUID) -> Void

    var body: some View {
        ForEach(tree.children(of: parentID).filter { !excluded.contains($0.id) }) { folder in
            if tree.children(of: folder.id).contains(where: { !excluded.contains($0.id) }) {
                Menu {
                    item(folder)
                    Divider()
                    FolderTreeMenuItems(tree: tree, parentID: folder.id, excluded: excluded, checked: checked, choose: choose)
                } label: {
                    Label(folder.name, systemImage: "folder")
                }
            } else {
                item(folder)
            }
        }
    }

    private func item(_ folder: LibraryFolder) -> some View {
        let isChecked = checked.contains(folder.id)
        return Toggle(isOn: Binding(get: { isChecked }, set: { _ in choose(folder.id) })) {
            Label(folder.name, systemImage: "folder")
        }
        .disabled(isChecked)
    }
}

/// Every Move to Folder menu: the tree with the rows' folder checked, then New Folder…, then Remove from Folder when they are filed.
struct EntryFolderMenuItems: View {
    let model: AppModel
    let entries: [LibraryEntry]

    var body: some View {
        let tree = model.libraryFolders
        let ids = entries.map(\.id)
        let homes = Set(entries.map { tree.folderID(of: $0) })
        if !tree.isEmpty {
            FolderTreeMenuItems(
                tree: tree, parentID: nil, checked: homes.count == 1 ? Set(homes.compactMap { $0 }) : []
            ) { model.fileEntries(ids, in: $0) }
            Divider()
        }
        Button("New Folder…") { model.askForNewFolder(.entries(ids)) }
            .axLeaf("MenuItem.NewFolder")
        if homes != [nil] {
            Button("Remove from Folder") { model.fileEntries(ids, in: nil) }
                .axLeaf("MenuItem.RemoveFromFolder")
        }
    }
}
