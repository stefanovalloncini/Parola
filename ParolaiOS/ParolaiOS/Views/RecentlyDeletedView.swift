import SwiftUI
import ParolaCore

struct RecentlyDeletedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The entries the question on screen counts, and the only ones its answer deletes.
    @State private var confirming: [LibraryEntry.ID] = []
    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .recentlyDeleted
    @State private var selected = Set<LibraryEntry.ID>()
    @State private var editMode: EditMode = .inactive

    enum SortOrder: String, CaseIterable, Identifiable {
        case recentlyDeleted
        case deletedEarliest
        case titleAscending
        case titleDescending

        var id: String { rawValue }

        var label: LocalizedStringResource {
            switch self {
            case .recentlyDeleted: "Recently deleted"
            case .deletedEarliest: "Deleted earliest"
            case .titleAscending: "Title A→Z"
            case .titleDescending: "Title Z→A"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.deletedEntries.isEmpty {
                    empty
                } else if visibleEntries.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    list
                }
            }
            .navigationTitle("Recently Deleted")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(when: !model.deletedEntries.isEmpty, text: $searchText, prompt: "Search")
            .environment(\.editMode, $editMode)
            .toolbar { toolbarContent }
            .confirmationDialog(
                confirmationTitle,
                isPresented: Binding(get: { !confirming.isEmpty }, set: { if !$0 { confirming = [] } }),
                titleVisibility: .visible
            ) {
                Button("Delete permanently", role: .destructive) { purgeConfirmed() }
                Button("Cancel", role: .cancel) { confirming = [] }
            } message: {
                Text("This can’t be undone.")
            }
        }
    }

    private var list: some View {
        List(selection: $selected) {
            Section {
                ForEach(visibleEntries) { entry in
                    row(entry)
                }
            } header: {
                Text("Transcripts are removed for good \(AppModel.trashRetentionDays) days after you delete them.")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .textCase(nil)
            }
        }
        .listStyle(.plain)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if editMode.isEditing {
                Button("Done", role: .confirm) { setEditing(false) }
            } else {
                Button("Edit") { setEditing(true) }
                    .disabled(model.deletedEntries.isEmpty)
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Sort", selection: $sortOrder) {
                    ForEach(SortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button { model.restoreAllDeleted() } label: {
                    Label("Recover All", systemImage: "arrow.uturn.backward")
                }
                Button(role: .destructive) { confirming = visibleEntries.map(\.id) } label: {
                    Label("Delete All…", systemImage: "trash")
                }
                .disabled(visibleEntries.isEmpty)
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(Text("More"))
            .disabled(model.deletedEntries.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) { dismiss() }
        }
        if editMode.isEditing {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Recover") {
                    for id in selected { model.restoreEntry(id) }
                    selected = []
                }
                .disabled(selected.isEmpty)
                Spacer()
                Button("Delete", role: .destructive) { confirming = selectedOnScreen }
                    .disabled(selectedOnScreen.isEmpty)
            }
        }
    }

    private func setEditing(_ editing: Bool) {
        withAnimation { editMode = editing ? .active : .inactive }
        if !editing { selected = [] }
    }

    private var confirmationTitle: LocalizedStringKey {
        confirming.count > 1 ? "Delete \(confirming.count) items permanently?" : "Delete permanently?"
    }

    private func purgeConfirmed() {
        model.purgeDeleted(confirming)
        selected.subtract(confirming)
        confirming = []
    }

    private var selectedOnScreen: [LibraryEntry.ID] {
        visibleEntries.map(\.id).filter { selected.contains($0) }
    }

    private var visibleEntries: [LibraryEntry] {
        let filtered: [LibraryEntry]
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            filtered = model.deletedEntries
        } else {
            let needle = trimmed.lowercased()
            filtered = model.deletedEntries.filter {
                LibraryEntryDisplay.listTitle(for: $0, showsAITitle: .unlessNamed).lowercased().contains(needle)
            }
        }
        switch sortOrder {
        case .recentlyDeleted:
            return filtered.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        case .deletedEarliest:
            return filtered.sorted { ($0.deletedAt ?? .distantFuture) < ($1.deletedAt ?? .distantFuture) }
        case .titleAscending:
            return LibrarySort.byTitle(filtered, .orderedAscending)
        case .titleDescending:
            return LibrarySort.byTitle(filtered, .orderedDescending)
        }
    }

    static func daysLeft(deletedAt: Date?, now: Date = Date()) -> Int? {
        guard let deletedAt else { return nil }
        let calendar = Calendar.current
        let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: deletedAt), to: calendar.startOfDay(for: now)).day ?? 0
        return max(AppModel.trashRetentionDays - elapsed, 0)
    }

    private func row(_ entry: LibraryEntry) -> some View {
        let left = Self.daysLeft(deletedAt: entry.deletedAt)
        let urgent = left.map { $0 <= 3 } ?? false
        return HStack(spacing: DS.Spacing.regular) {
            EntryTile(kind: EntrySourceKind(entry: entry))
            VStack(alignment: .leading, spacing: 3) {
                Text(LibraryEntryDisplay.listTitle(for: entry, showsAITitle: .unlessNamed))
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                HStack(spacing: DS.Spacing.tight) {
                    if let left {
                        Text("\(left) days left")
                            .foregroundStyle(urgent ? Color.red : Color.secondary)
                    }
                    if let duration = LibraryRowFormat.duration(entry.durationSeconds) {
                        Text("· \(duration)").foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.monospacedDigit())
                .lineLimit(1)
                if let left {
                    decayStrip(daysLeft: left)
                }
            }
            Spacer(minLength: 0)
        }
        // Beside a keyboard an iPad fills a selected row with the accent, and the days on it can't be read.
        .foregroundStyle(Color.primary, Color.secondary)
        .listRowBackground(selected.contains(entry.id) ? DS.Color.selectionWash : Color.clear)
        .padding(.vertical, DS.Spacing.tight)
        .listRowInsets(EdgeInsets(top: 6, leading: DS.Layout.screenMargin, bottom: 6, trailing: DS.Layout.screenMargin))
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { model.restoreEntry(entry.id) } label: {
                Label("Recover", systemImage: "arrow.uturn.backward")
            }
            .tint(DS.Color.accentFill)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { confirming = [entry.id] } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .tag(entry.id)
    }

    private func decayStrip(daysLeft: Int) -> some View {
        Capsule()
            .fill(Color(.tertiarySystemFill))
            .frame(height: 2)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(DS.Color.accentFill)
                        .frame(width: proxy.size.width * min(max(Double(daysLeft) / Double(AppModel.trashRetentionDays), 0), 1))
                }
            }
            .accessibilityHidden(true)
    }

    private var empty: some View {
        ContentUnavailableView(
            "No Deleted Transcripts",
            systemImage: "trash",
            description: Text("Transcripts you delete stay here for \(AppModel.trashRetentionDays) days.")
        )
    }
}
