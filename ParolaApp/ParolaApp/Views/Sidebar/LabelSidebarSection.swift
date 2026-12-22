import SwiftUI
import UniformTypeIdentifiers
import ParolaCore

/// The library's labels by name; nothing at all while no transcript carries one.
struct LabelSidebarSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.labels.rows.isEmpty {
            Section("Labels") {
                ForEach(model.labels.rows) { row in
                    LabelSidebarRow(row: row)
                }
            }
        }
    }
}

private struct LabelSidebarRow: View {
    let row: LabelRow
    @Environment(AppModel.self) private var model
    @State private var targeted = false

    var body: some View {
        Label {
            Text(verbatim: row.name)
        } icon: {
            SidebarIcon { LabelDot(tint: model.labels.tint(of: row.name), side: 11) }
        }
        .badge(row.count)
        .tag(SidebarItem.label(row.key))
        .sidebarDropHighlight(targeted)
        .contextMenu { LabelRowMenu(labels: model.labels, row: row) }
        .onDrop(of: [.parolaRowDrag], delegate: LabelRowDropDelegate(name: row.name, labels: model.labels) { targeted = $0 })
        .accessibilityValue(Text(FolderCopy.spokenValue(count: row.count)))
        .axLeaf("Row.Label.\(row.name)")
    }
}

/// A label's right-click: its name, its colour, and taking it off everything.
struct LabelRowMenu: View {
    let labels: LabelsController
    let row: LabelRow

    var body: some View {
        Group {
            Button("Rename…", systemImage: "pencil") { labels.askToRename(key: row.key) }
                .axLeaf("MenuItem.RenameLabel")
            Menu("Color", systemImage: "paintpalette") {
                ForEach(LibraryTint.allCases) { color($0) }
                Divider()
                color(nil)
            }
            .axLeaf("MenuItem.LabelColor")
            Divider()
            Button("Delete Label…", systemImage: "trash", role: .destructive) { labels.askToDelete(row) }
                .axLeaf("MenuItem.DeleteLabel")
        }
        .menuIcons()
    }

    private func color(_ tint: LibraryTint?) -> some View {
        Toggle(isOn: Binding(get: { labels.tint(of: row.name) == tint }, set: { _ in labels.setTint(tint, of: row.name) })) {
            LabelMenuTitle(color: tint)
        }
        .axLeaf("MenuItem.LabelColor.\(tint?.rawValue ?? "none")")
    }
}

/// Transcripts dropped on a label get it; they stay where they are filed.
struct LabelRowDropDelegate: DropDelegate {
    let name: String
    let labels: LabelsController
    let setTargeted: (Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.parolaRowDrag]) }

    func dropEntered(info: DropInfo) { setTargeted(true) }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func dropExited(info: DropInfo) { setTargeted(false) }

    func performDrop(info: DropInfo) -> Bool {
        setTargeted(false)
        let rows = info.itemProviders(for: [.parolaRowDrag])
        guard !rows.isEmpty else { return false }
        Task { @MainActor [labels, name] in
            labels.addLabel(name, to: await RowDrag.strings(from: rows, type: .parolaRowDrag))
        }
        return true
    }
}

extension View {
    /// The wash behind a sidebar row that would take what is being dragged over it.
    func sidebarDropHighlight(_ targeted: Bool) -> some View {
        background {
            if targeted {
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(DS.Color.accent.opacity(0.22))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -2)
            }
        }
    }
}
