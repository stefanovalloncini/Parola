import SwiftUI
import ParolaCore

enum RecentlyDeletedCategoryFilter: String, CaseIterable, Identifiable {
    case all, transcriptions, meetings, dictations
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All Kinds"
        case .transcriptions: return "Transcriptions"
        case .meetings: return "Meetings"
        case .dictations: return "Dictations"
        }
    }

    var category: EntryCategory? {
        switch self {
        case .all: return nil
        case .transcriptions: return .transcription
        case .meetings: return .meeting
        case .dictations: return .dictation
        }
    }

    func matches(_ category: EntryCategory) -> Bool {
        guard let own = self.category else { return true }
        return own == category
    }
}

enum RecentlyDeletedSort: String, CaseIterable, Identifiable {
    case recentlyDeleted, deletedEarliest, titleAZ, titleZA
    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentlyDeleted: return "Most Time Left"
        case .deletedEarliest: return "Expiring First"
        case .titleAZ: return "Title A→Z"
        case .titleZA: return "Title Z→A"
        }
    }

    var groupsByDate: Bool {
        switch self {
        case .recentlyDeleted, .deletedEarliest: return true
        case .titleAZ, .titleZA: return false
        }
    }
}

struct RecentlyDeletedHeader: View {
    // Optional: AppKit can build a List cell after SwiftUI tore the List down, and a required read traps "No Observable object of type AppModel found".
    @Environment(AppModel.self) private var model: AppModel?
    @Binding var categoryFilter: RecentlyDeletedCategoryFilter
    @Binding var sortOption: RecentlyDeletedSort
    @Binding var confirmingEmpty: Bool
    let onRestoreSelection: () -> Void
    let onDeleteSelection: () -> Void

    var body: some View {
        PageHeader(
            title: "Recently Deleted",
            subtitle: RecentlyDeletedCopy.subtitle(
                count: model?.deletedEntries.count ?? 0,
                retentionDays: AppModel.trashRetentionDays
            )
        ) {
            if !(model?.deletedEntries.isEmpty ?? true) {
                ChipGroup {
                    kindMenu
                    sortMenu
                }
                ChipGroup(isLast: true) {
                    if selection.isEmpty {
                        deleteAllButton
                    } else {
                        restoreSelectionButton
                        deleteSelectionButton
                    }
                }
            }
        }
    }

    private var selection: Set<LibraryEntry.ID> { model?.recentlyDeletedSelection ?? [] }

    private var restoreSelectionButton: some View {
        Button(RecentlyDeletedCopy.restoreSelection(selection.count)) { onRestoreSelection() }
            .buttonStyle(DSPillButtonStyle(kind: .primary, size: .compact))
            .help("Put the selected items back in your library")
            .axLeaf("Selection.Button.Restore")
    }

    private var deleteSelectionButton: some View {
        Button {
            onDeleteSelection()
        } label: {
            Text(verbatim: RecentlyDeletedCopy.deleteSelection(selection.count))
                .foregroundStyle(DS.Color.dangerText)
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .help("Delete the selected items for good")
        .axLeaf("Selection.Button.DeletePermanently")
    }

    private var kindMenu: some View {
        Menu {
            RecentlyDeletedKindItems(selection: $categoryFilter)
        } label: {
            Text(LocalizedStringKey(categoryFilter.title))
        }
        .filterChip(isActive: categoryFilter != .all)
        .help("Filter by kind")
        .axLeaf("Filter.Menu.Kind")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $sortOption) {
                ForEach(RecentlyDeletedSort.allCases) { option in
                    Text(LocalizedStringKey(option.title)).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(LocalizedStringKey(sortOption == .deletedEarliest ? "Sort" : sortOption.title), systemImage: "arrow.up.arrow.down")
        }
        .labelStyle(.titleAndIcon)
        .filterChip()
        .help("Sort")
        .accessibilityValue(Text(LocalizedStringKey(sortOption.title)))
        .axLeaf("Toolbar.Menu.Sort")
    }

    private var deleteAllButton: some View {
        Button {
            confirmingEmpty = true
        } label: {
            Text("Delete All…")
                .foregroundStyle(DS.Color.dangerText)
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .help("Delete every item in Recently Deleted")
        .axLeaf("Toolbar.Button.EmptyTrash")
    }
}

/// An inline picker, so the kind on show carries the tick.
struct RecentlyDeletedKindItems: View {
    @Binding var selection: RecentlyDeletedCategoryFilter

    var body: some View {
        Picker("Kind", selection: $selection) {
            Text(LocalizedStringKey(RecentlyDeletedCategoryFilter.all.title)).tag(RecentlyDeletedCategoryFilter.all)
            Divider()
            ForEach(RecentlyDeletedCategoryFilter.allCases.filter { $0 != .all }) { option in
                Text(LocalizedStringKey(option.title)).tag(option)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}
