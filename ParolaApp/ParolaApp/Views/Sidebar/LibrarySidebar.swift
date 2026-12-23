import SwiftUI
import ParolaCore

/// A native sidebar list: places only, counts as badges.
struct LibrarySidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let people = sidebarPeople
        SidebarShortcutsHost {
            sidebarList(people: people)
        }
        .navigationSplitViewColumnWidth(
            min: MainWindowLayout.sidebarMinWidth,
            ideal: MainWindowLayout.sidebarIdealWidth,
            max: MainWindowLayout.sidebarMaxWidth
        )
    }

    private func sidebarList(people: [Person]) -> some View {
        List(selection: selection(people: people)) {
            if model.stageHoldsTake {
                Section {
                    SidebarRecordingRow(isSelected: current(people: people.map(\.id)) == .recording)
                        .axLeaf("Row.Recording")
                }
            }
            if model.sidebarRunName != nil {
                Section {
                    SidebarRunRow()
                        .axLeaf("Row.Run")
                }
            }
            Section {
                Label { Text("Library") } icon: { SidebarIcon("books.vertical") }
                    .badge(model.libraryCounts.total)
                    .tag(SidebarItem.library)
                    .axLeaf("Row.Library")
                ForEach(categories, id: \.self) { category in
                    Label { Text(LocalizedStringKey(libraryCategoryName(category))) } icon: { SidebarIcon(DS.categorySymbol(for: category)) }
                        .badge(model.libraryCounts.count(of: category))
                        .tag(SidebarItem.category(category))
                        .axLeaf("Row.\(libraryCategoryName(category))")
                }
            }
            FolderSidebarSection()
            LabelSidebarSection()
            if !people.isEmpty {
                PeopleSidebarSection(people: people)
            }
            if let activity = queueActivity {
                // The files a quit or a lost connection left waiting run only once the person says so, as in a paused queue.
                let paused = model.batchQueuePaused || model.canResumeBatch
                Section("Activity") {
                    Label { Text("Queue") } icon: { SidebarIcon(Self.queueSymbol(for: activity, paused: paused)) }
                        .badge(activity.count)
                        .badgeProminence(activity.isFailed ? .increased : .standard)
                        .accessibilityValue(activity.isFailed ? Text("Activity.Failed") : paused ? Text("Paused") : Text(verbatim: ""))
                        .help(paused && !activity.isFailed ? QueueCopy.waiting(activity.count) : "")
                        .tag(SidebarItem.activity)
                        .axLeaf("Row.Activity")
                }
            }
            if let store = model.watchedFoldersIfWatching {
                UnavailableWatchedFolders(store: store)
            }
            Section {
                Label { Text("Statistics") } icon: { SidebarIcon("chart.xyaxis.line") }
                    .tag(SidebarItem.statistics)
                    .axLeaf("Row.Statistics")
                Label { Text("Recently Deleted") } icon: { SidebarIcon("trash") }
                    .badge(model.deletedEntries.count)
                    .tag(SidebarItem.recentlyDeleted)
                    .axLeaf("Row.RecentlyDeleted")
            }
        }
        .listStyle(.sidebar)
        .onKeyPress(.return) {
            switch current(people: people.map(\.id)) {
            case .folder(let id)?: model.beginFolderRename(id)
            case .label(let key)?: model.labels.askToRename(key: key)
            default: return .ignored
            }
            return .handled
        }
        .axBranch("Sidebar")
    }

    /// Read from the model on every pass, so a page opened from a menu or the bridge moves the highlight too; the Recording row lights itself.
    private func selection(people: [Person]) -> Binding<SidebarItem?> {
        let ids = people.map(\.id)
        return Binding(
            get: {
                _ = model.sidebarRefusedPicks
                let item = current(people: ids)
                return item == .recording ? nil : item
            },
            set: { item in
                guard let item else { return }
                Self.pick(item, model: model, changesPage: item != current(people: ids))
                Task { await letGoIfRefused(item, people: ids) }
            }
        )
    }

    /// A click or an arrow key onto another page: the row's new highlight goes to the screen first, then the page is built in its one long turn.
    static func pick(_ item: SidebarItem, model: AppModel, changesPage: Bool) {
        if changesPage {
            if let hook = model.sidebarPickAcknowledger { hook() } else { acknowledge(model.mainWindow) }
        }
        open(item, model: model)
    }

    static func acknowledge(_ window: NSWindow?) {
        window?.displayIfNeeded()
        CATransaction.flush()
    }

    private func current(people: [UUID]) -> SidebarItem? {
        SidebarSelection.current(
            model.sidebarPage,
            sidebarPeople: people,
            folders: model.libraryFolders,
            labels: model.labels.rows.map(\.key),
            showsActivity: queueActivity != nil,
            showsRecording: model.stageHoldsTake
        )
    }

    /// The Queue row stays while its page is open, even with nothing left to run; it leaves when the page does.
    private var queueActivity: SidebarActivity? {
        model.sidebarActivity ?? (model.route == .queue ? .inProgress(count: 0) : nil)
    }

    static func queueSymbol(for activity: SidebarActivity, paused: Bool) -> String {
        paused && !activity.isFailed ? "pause.circle" : activity.systemImage
    }

    /// Checked once the transcript a pick closes is gone, so a page that does open never blinks its row.
    private func letGoIfRefused(_ item: SidebarItem, people: [UUID]) async {
        await model.awaitTranscriptClose()
        if current(people: people) != item { model.sidebarRefusedPicks &+= 1 }
    }

    private static func open(_ item: SidebarItem, model: AppModel) {
        switch item {
        case .recording: model.showStage()
        case .library: model.goHome()
        case .category(let category): model.browseCategory(category)
        case .person(let id): model.browsePerson(id)
        case .folder(let id): model.browseFolder(id)
        case .label(let key): if let label = model.labels.row(key: key) { model.browseLabel(label.name) }
        case .activity: model.openQueue()
        case .statistics: model.openStatistics()
        case .recentlyDeleted: model.openRecentlyDeleted()
        }
    }

    private var categories: [EntryCategory] { EntryCategory.shown(by: model.features) }

    private var sidebarPeople: [Person] {
        guard PeopleSidebarSection.isVisible(showMostUsed: model.settings.showMostUsedPeople, people: model.peopleController.people) else {
            return []
        }
        return model.peopleController.mostUsedPeople(limit: PeopleSidebarSection.rowLimit)
    }
}

/// Every sidebar icon sits centred in a slot of one width, and a wider one is scaled down to fit it, so the labels start at one x. The slot follows the system's sidebar icon size.
struct SidebarIcon<Content: View>: View {
    @Environment(\.sidebarRowSize) private var rowSize
    @State private var naturalWidth: CGFloat = 0
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    init(_ systemName: String) where Content == Image {
        self.init { Image(systemName: systemName) }
    }

    private var slotWidth: CGFloat {
        switch rowSize {
        case .small: 21
        case .large: 27
        default: 24
        }
    }

    var body: some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { naturalWidth = $0 }
            .scaleEffect(naturalWidth > slotWidth ? slotWidth / naturalWidth : 1)
            .frame(width: slotWidth)
    }
}

extension EntryCategory {
    /// The categories this build shows, in sidebar order; the sidebar and the Move to menu list the same ones.
    static func shown(by features: FeatureSet) -> [EntryCategory] {
        var rows: [EntryCategory] = [.transcription]
        if features.isEnabled(.meetings) { rows.append(.meeting) }
        if features.isEnabled(.dictation) { rows.append(.dictation) }
        return rows
    }
}
