import SwiftUI
import ParolaCore

/// The rows a focused library list has selected, as the File menu's row commands act on them.
struct LibraryRowsTarget: Equatable {
    let ids: [LibraryEntry.ID]
    let pins: Bool
    let renameTargetID: LibraryEntry.ID?
    let rename: (LibraryEntry) -> Void
    let delete: (Set<LibraryEntry.ID>) -> Void

    init(entries: [LibraryEntry], rename: @escaping (LibraryEntry) -> Void, delete: @escaping (Set<LibraryEntry.ID>) -> Void) {
        ids = entries.map(\.id)
        pins = Self.pins(entries)
        renameTargetID = entries.count == 1 ? entries.first?.id : nil
        self.rename = rename
        self.delete = delete
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ids == rhs.ids && lhs.pins == rhs.pins && lhs.renameTargetID == rhs.renameTargetID
    }

    /// Pin unless every row is pinned already, as Mail's Flag does for a mixed selection.
    static func pins(_ entries: [LibraryEntry]) -> Bool {
        entries.contains { !$0.pinned }
    }

    /// Keep Audio unless every row with audio is kept already.
    static func keepsAudio(_ entries: [LibraryEntry]) -> Bool {
        entries.contains { AppModel.hasStoredAudio($0) && !$0.keepsAudio }
    }

    /// The "…" menu acts on the selection when its row is part of it, as the right-click menu does; the ids are resolved against the library, not a list that may be a pass behind.
    static func menuEntries(for entry: LibraryEntry, selection: Set<LibraryEntry.ID>, in entries: [LibraryEntry]) -> [LibraryEntry] {
        guard selection.contains(entry.id) else { return [entry] }
        return entries.filter { selection.contains($0.id) }
    }

    /// The shelf's entries come first, as they sit above the list.
    static func selectedEntries(
        _ selection: Set<LibraryEntry.ID>, in items: [LibraryListItem], shelf: [LibraryRowDisplay] = []
    ) -> [LibraryEntry] {
        let shelved = shelf.lazy.filter { selection.contains($0.id) }.map(\.entry)
        let listed = items.lazy.compactMap { item -> LibraryEntry? in
            guard case .entry(let row) = item, selection.contains(row.id) else { return nil }
            return row.entry
        }
        return Array(shelved) + Array(listed)
    }
}

/// One row goes at once; several ask first, as the header's Delete does.
enum LibraryDeleteRequest: Equatable {
    case none
    case now
    case confirm

    static func forSelection(count: Int) -> LibraryDeleteRequest {
        switch count {
        case 0: .none
        case 1: .now
        default: .confirm
        }
    }
}

/// A page's Delete: a row in the selection goes at once and the selection moves on to the next; several rows become the selection and ask first, and the alert deletes it.
@MainActor
struct LibraryRowDeletion {
    let model: AppModel
    let selection: Binding<Set<LibraryEntry.ID>>
    let pendingBulkDelete: Binding<Bool>
    let order: () -> [LibraryEntry.ID]

    func callAsFunction(_ ids: Set<LibraryEntry.ID>) {
        switch LibraryDeleteRequest.forSelection(count: ids.count) {
        case .none:
            break
        case .now:
            if !selection.wrappedValue.isDisjoint(with: ids) {
                selection.wrappedValue = LibrarySelectionRules.nextAfterRemoving(ids, in: order()).map { [$0] } ?? []
            }
            model.deleteEntries(Array(ids))
        case .confirm:
            selection.wrappedValue = ids
            pendingBulkDelete.wrappedValue = true
        }
    }
}

extension FocusedValues {
    @Entry var libraryRows: LibraryRowsTarget?
}

/// File's CSV items: the export takes the Library's selected rows when two or more are selected, the whole library otherwise.
struct MeetingCSVCommands: View {
    let model: AppModel
    let csv: MeetingCSVController
    @FocusedValue(\.libraryRows) private var rows
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Divider()
        Button("Import Meetings from CSV…") {
            let folder = model.menuIntakeFolder
            model.showMainWindow { openWindow(id: MainWindowScene.id) }
            csv.chooseFileToImport(into: folder)
        }
        .disabled(csv.isBusy || model.introduction.isPresented)
        .axLeaf("Menu.File.ImportMeetingsCSV")
        let selected = rows?.ids ?? []
        let count = csv.entriesToExport(selected).count
        Button(exportTitle(selected, count: count)) { csv.exportLibrary(selected) }
            .disabled(csv.isBusy || count == 0 || model.introduction.isPresented)
            .axLeaf("Menu.File.ExportLibraryCSV")
    }

    private func exportTitle(_ selected: [LibraryEntry.ID], count: Int) -> String {
        MeetingCSVController.exportsSelection(selected)
            ? String(localized: "Export \(count) Recordings as CSV…")
            : String(localized: "Export Library as CSV…")
    }
}

struct LibraryRowCommands: View {
    let model: AppModel
    @FocusedValue(\.libraryRows) private var rows

    var body: some View {
        let hasRows = !(rows?.ids.isEmpty ?? true)
        Divider()
        Button(rows?.pins == false ? "Unpin" : "Pin") {
            guard let rows else { return }
            model.setPinned(rows.pins, for: rows.ids)
        }
        .disabled(!hasRows)
        .axLeaf("Menu.File.Pin")
        Button("Rename…") {
            guard let rows, let id = rows.renameTargetID, let entry = model.libraryEntry(id: id) else { return }
            rows.rename(entry)
        }
        .disabled(rows?.renameTargetID == nil)
        .axLeaf("Menu.File.Rename")
        Button("Move to Recently Deleted") { if let rows { rows.delete(Set(rows.ids)) } }
            .keyboardShortcut(.delete, modifiers: [.command])
            .disabled(!hasRows)
            .axLeaf("Menu.File.MoveToRecentlyDeleted")
    }
}
