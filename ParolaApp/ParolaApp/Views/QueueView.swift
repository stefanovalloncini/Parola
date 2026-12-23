import SwiftUI
import ParolaCore

/// The one page for queued work: the files waiting, running and done, with the export presets beside them in the inspector.
struct QueueView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(QueueInspectorVisibility.preferenceKey, store: DefaultsStore.current) private var inspectorShown = false
    @State private var searchText: String = ""
    @State private var sortOption: SortOption = .queueOrder
    @State private var selection: Set<BatchJob.ID> = []
    @State private var confirmingCancelAll = false
    @State private var titleInToolbar = false
    @State private var fileSizes: [URL: Int] = [:]

    enum SortOption: String, CaseIterable, Identifiable {
        case queueOrder = "Queue Order"
        case newestFirst = "Newest First"
        case nameAscending = "Name A→Z"
        case nameDescending = "Name Z→A"
        case largestFirst = "Largest First"

        var id: String { rawValue }
    }

    var body: some View {
        page
            .frame(minWidth: MainWindowLayout.pageFloor, maxWidth: .infinity, maxHeight: .infinity)
            .inspector(isPresented: inspectorPresented) {
                QueueInspector()
                    .headerBand()
                    .toolbar {
                        if inspectorShown {
                            ToolbarItem(placement: .primaryAction) {
                                InspectorToolbarToggle()
                            }
                        }
                    }
                    .inspectorColumnWidth(MainWindowLayout.batchExportPaneWidth)
            }
            .onChange(of: inspectorShown, initial: true) { _, shown in
                model.queueInspectorShown = shown
            }
        .background(DS.Palette.page)
        .headerBandPage()
        .toolbar {
            // A centred title beside the export column's separator pushes Record, + and the toggle over the column.
            if !inspectorShown {
                ToolbarItem(placement: .principal) {
                    CompactPageTitle(
                        title: String(localized: "Queue"),
                        count: QueueCount.count(for: model.batchBuckets.allRows).nonZero,
                        isShown: $titleInToolbar,
                        hidden: false
                    )
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .toolbarSearch(text: $searchText, for: .queue)
        .background(QueueListMenusPublisher(sort: $sortOption))
        .confirmationDialog(QueueCopy.cancelAllTitle(QueueCount.count(for: model.batchBuckets.allRows)), isPresented: $confirmingCancelAll) {
            Button("Cancel All", role: .destructive) { model.cancelAllInFlightBatchJobs() }
            Button("Keep Transcribing", role: .cancel) {}
        } message: {
            Text("They stay in the list, and Retry starts them again.")
        }
        .task(id: SizeProbe(urls: sortOption == .largestFirst ? model.batchBuckets.allRows.map(\.url) : [])) {
            await refreshFileSizes()
        }
        .onChange(of: selection) { _, chosen in
            model.selectedBatchJobID = firstShown(in: chosen)
        }
        .onChange(of: model.batchBuckets.allRows.map(\.id)) { _, ids in
            let live = Set(ids)
            if !selection.isSubset(of: live) { selection.formIntersection(live) }
        }
        .axBranch("Queue")
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(get: { inspectorShown }, set: { _ in })
    }

    private struct SizeProbe: Hashable {
        let urls: [URL]
    }

    /// Cached once per queue change and read off the main thread: statting every file inside the sort would hit the disk on every progress tick.
    private func refreshFileSizes() async {
        let files = Self.sizedFiles(of: model.batchBuckets.allRows)
        guard sortOption == .largestFirst, Set(files.keys) != Set(fileSizes.keys) else { return }
        let sizes = try? await OffMain.io(qos: .utility) { Self.sizes(of: files) }
        fileSizes = sizes ?? [:]
    }

    /// The files each row weighs for Largest First: a conversation its tracks, not its mix, which isn't written yet.
    nonisolated static func sizedFiles(of rows: [BatchJob]) -> [URL: [URL]] {
        Dictionary(rows.map { ($0.url, $0.tracks?.map(\.url) ?? [$0.url]) }, uniquingKeysWith: { first, _ in first })
    }

    /// Reads the disk, so it runs off the main thread.
    nonisolated static func sizes(of files: [URL: [URL]]) -> [URL: Int] {
        files.mapValues { urls in urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } }
    }

    /// The first row of the selection in the order the list shows, which is what the model's one selected job follows.
    private func firstShown(in chosen: Set<BatchJob.ID>) -> BatchJob.ID? {
        sections.lazy.flatMap(\.jobs).first { chosen.contains($0.id) }?.id
    }

    private var sections: [JobListSection] {
        JobListLayout.sections(buckets: model.batchBuckets, query: searchText, sort: sortOption, sizes: fileSizes)
    }

    // MARK: - Page

    @ViewBuilder
    private var page: some View {
        if model.batchIsEmpty {
            pageWithMessage(showsControls: false) {
                if Self.showsEmptyState(for: model) { empty } else { Spacer(minLength: 0) }
            }
        } else {
            let sections = sections
            if sections.isEmpty {
                pageWithMessage(showsControls: true) {
                    NoResultsView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                JobList(
                    sections: sections,
                    selection: $selection,
                    canReorder: JobListLayout.allowsReorder(sort: sortOption, query: searchText),
                    cancelAll: { confirmingCancelAll = true },
                    titleScrolledAway: $titleInToolbar
                ) {
                    pageTop(showsControls: true)
                        .pageHeaderInListRow()
                        .padding(.top, DS.Layout.pageHeaderTopInList)
                }
            }
        }
    }

    /// An empty page and a search with no hits keep the title block above their message; a list takes it as its first row.
    private func pageWithMessage<Message: View>(showsControls: Bool, @ViewBuilder _ message: () -> Message) -> some View {
        VStack(spacing: 0) {
            pageTop(showsControls: showsControls)
                .readingColumnMargins()
                .padding(.top, DS.Layout.pageHeaderTop)
            message()
        }
    }

    private func pageTop(showsControls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(
                title: "Queue",
                subtitle: QueueCount.label(for: model.batchBuckets.allRows),
                trailing: { controls(showsControls: showsControls) }
            )
            QueueNotices()
                .padding(.horizontal, DS.Spacing.large)
        }
    }

    /// Not while files are checked: the notice above says what is happening, and an empty state would invite a second drop.
    static func showsEmptyState(for model: AppModel) -> Bool {
        model.batchIsEmpty && model.batchFilesBeingChecked == 0
    }

    private var empty: some View {
        EmptyStateView(
            systemImage: DS.Symbol.queue,
            title: "Nothing Queued",
            message: "Files you add or drop on the window are transcribed one at a time."
        ) {
            Button {
                model.presentBatchOpenPanel()
            } label: {
                Text("Add Files…")
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .axLeaf("Button.AddFiles")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .axBranch("Empty")
    }

    // MARK: - Header controls

    @ViewBuilder
    private func controls(showsControls: Bool) -> some View {
        if showsControls {
            addFilesChip
            saveToMenu
            sortMenu
            clearFinishedChip
            if model.canPauseBatchQueue {
                QueuePauseButton()
            }
            if model.batchBuckets.hasInFlight {
                QueueCancelAllButton { confirmingCancelAll = true }
            }
        }
    }

    private var addFilesChip: some View {
        Button {
            model.presentBatchOpenPanel()
        } label: {
            Label("Add Files…", systemImage: DS.Symbol.openFiles)
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .axLeaf("Toolbar.Button.AddFiles")
    }

    private var saveToMenu: some View {
        Menu {
            QueueFolderChoices(
                model: model, current: .some(model.queueDefaultFolder),
                choose: { model.settings.queueSaveToFolder = $0 },
                createFolder: { model.askForNewFolder(.queueDefault) }
            )
        } label: {
            Label(saveToName, systemImage: "folder")
        }
        .labelStyle(.titleAndIcon)
        .filterChip()
        .help("Save to")
        .accessibilityLabel("Save to")
        .accessibilityValue(Text(verbatim: saveToName))
        .axLeaf("Toolbar.Menu.SaveTo")
    }

    private var saveToName: String {
        model.queueDefaultFolder.flatMap { model.libraryFolders.folder(id: $0)?.name } ?? String(localized: "Library")
    }

    private var clearFinishedChip: some View {
        Button {
            model.clearFinishedBatchJobs()
        } label: {
            Text("Clear Finished")
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .disabled(!model.batchBuckets.hasFinished)
        .help("Take the finished files off the list. Running and waiting files stay.")
        .axLeaf("Toolbar.Button.ClearFinished")
    }

    /// Idle whatever the order, since ordering isn't filtering; an order other than the queue's own is named on the chip.
    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sortOption) {
                ForEach(SortOption.allCases) { option in
                    Text(LocalizedStringKey(option.rawValue)).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(
                sortOption == .queueOrder ? LocalizedStringKey("Sort") : LocalizedStringKey(sortOption.rawValue),
                systemImage: "arrow.up.arrow.down"
            )
        }
        .labelStyle(.titleAndIcon)
        .filterChip()
        .help("Sort")
        .accessibilityLabel("Sort")
        .accessibilityValue(sortOption == .queueOrder ? Text(verbatim: "") : Text(LocalizedStringKey(sortOption.rawValue)))
        .axLeaf("Toolbar.Menu.Sort")
    }

    static func dragProvider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        RowDrag.mark(provider)
        return provider
    }
}

private extension Int {
    var nonZero: Int? { self > 0 ? self : nil }
}

/// The header's one way to stop work, and it only asks.
struct QueueCancelAllButton: View {
    let ask: () -> Void

    var body: some View {
        Button(action: ask) {
            Text("Cancel All…")
                .foregroundStyle(DS.Color.dangerText)
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .axLeaf("Toolbar.Button.CancelAll")
    }
}

/// The header's Pause; while the queue is paused its notice offers Resume instead.
struct QueuePauseButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.pauseBatchQueue()
        } label: {
            Label("Pause", systemImage: "pause.fill")
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .help("The file being transcribed finishes; the rest wait until you resume.")
        .accessibilityLabel("Pause Queue")
        .axLeaf("Toolbar.Button.PauseQueue")
    }
}

/// Library, the folders in sidebar order with nesting as indent, then New Folder…; the check marks the one shared choice.
struct QueueFolderChoices: View {
    let model: AppModel
    /// `.some(nil)` is the Library; `nil` means the rows disagree, so nothing is checked.
    let current: UUID??
    let choose: (UUID?) -> Void
    let createFolder: () -> Void

    static func flattened(_ tree: LibraryFolderTree, under parent: UUID? = nil, depth: Int = 0) -> [(folder: LibraryFolder, depth: Int)] {
        tree.children(of: parent).flatMap { [($0, depth)] + flattened(tree, under: $0.id, depth: depth + 1) }
    }

    var body: some View {
        Picker("Save to", selection: Binding(get: { current }, set: { if let choice = $0 { choose(choice) } })) {
            Text("Library").tag(UUID??.some(nil))
            ForEach(Self.flattened(model.libraryFolders), id: \.folder.id) { item in
                Text(verbatim: String(repeating: "\u{2003}", count: item.depth) + item.folder.name).tag(UUID??.some(item.folder.id))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button("New Folder…", action: createFolder)
            .axLeaf("MenuItem.NewFolder")
    }
}

/// The default model, then every installed one; the check marks the rows' shared pick.
struct QueueModelChoices: View {
    let model: AppModel
    let variants: [ModelVariant]
    /// `.some(nil)` is the default model; `nil` means the rows disagree, so nothing is checked.
    let current: String??
    let choose: (String?) -> Void

    var body: some View {
        Picker("Model", selection: Binding(get: { current }, set: { if let choice = $0 { choose(choice) } })) {
            Text(verbatim: String(localized: "Default (\(AppModel.modelLabel(model.settings.selectedModel)))")).tag(String??.some(nil))
            ForEach(variants, id: \.id) { variant in
                Text(verbatim: "\(variant.displayName) — \(variant.engineID.displayName)").tag(String??.some(variant.id))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// The right-click menu for the rows it was opened on: the selection when the clicked row is in it.
struct QueueRowMenu: View {
    let model: AppModel
    let ids: Set<BatchJob.ID>
    let cancelAll: () -> Void

    /// Moving the waiting rows already at the head of the line would change nothing, so the item stays out.
    static func offersMoveToTop(selected waiting: [BatchJob], queue pending: [BatchJob]) -> Bool {
        guard !waiting.isEmpty else { return false }
        return Set(pending.prefix(waiting.count).map(\.id)) != Set(waiting.map(\.id))
    }

    var body: some View {
        MenuActionGroups(groups: Self.groups(model: model, ids: ids, cancelAll: cancelAll))
    }

    /// A finished file's exports when it has any, the file itself when not: the exports sit beside it either way. A link has no file to show.
    static func revealed(_ done: [BatchJob], exports: [BatchJob.ID: BatchJobExports]) -> [URL] {
        done.flatMap { job in
            let written = exports[job.id]?.written ?? []
            return written.isEmpty ? job.tracks?.map(\.url) ?? [job.url] : written
        }.filter(\.isFileURL)
    }

    /// The menu's items for the jobs, which VoiceOver lists as a row's actions too.
    static func groups(model: AppModel, ids: Set<BatchJob.ID>, cancelAll: @escaping () -> Void) -> [[MenuActionItem]] {
        let jobs = model.batchJobs.filter { ids.contains($0.id) }
        let done = jobs.filter { $0.status == .done }
        let retryable = jobs.filter { $0.status == .failed || $0.status == .cancelled }
        let waiting = jobs.filter { $0.status == .pending }
        let running = jobs.filter { $0.status == .transcribing }
        var items: [MenuActionItem] = []
        if jobs.count == 1, let job = done.first {
            items.append(MenuActionItem(id: "open", title: Text("Open"), leaf: "Row.ContextMenuItem.Open") {
                model.openBatchJobTranscript(job.id)
            })
        }
        let revealed = revealed(done, exports: model.batchExports)
        if !revealed.isEmpty {
            items.append(MenuActionItem(id: "reveal", title: Text("Reveal in Finder"), leaf: "Row.ContextMenuItem.RevealInFinder") {
                NSWorkspace.shared.activateFileViewerSelecting(revealed)
            })
        }
        if !retryable.isEmpty {
            items.append(MenuActionItem(id: "retry", title: Text("Retry"), leaf: "Row.ContextMenuItem.Retry") {
                model.retryBatchJobs(Set(retryable.map(\.id)))
            })
        }
        if offersMoveToTop(selected: waiting, queue: model.batchBuckets.rows(.pending)) {
            items.append(MenuActionItem(id: "moveToTop", title: Text("Move to Top"), leaf: "Row.ContextMenuItem.MoveToTop") {
                model.moveBatchJobsToTop(Set(waiting.map(\.id)))
            })
        }
        let filable = jobs.filter { model.batchJobCanChangeFolder($0.id) }
        if !filable.isEmpty {
            let filableIDs = Set(filable.map(\.id))
            let homes = Set(filable.map(\.folderID))
            let choices = QueueFolderChoices(
                model: model, current: homes.count == 1 ? homes.first : nil,
                choose: { model.setBatchJobsFolder(filableIDs, to: $0) },
                createFolder: { model.askForNewFolder(.batchJobs(filableIDs)) }
            )
            items.append(MenuActionItem(
                id: "saveTo", title: Text("Save to"), submenu: AnyView(choices.environment(model)), leaf: "Row.ContextMenuItem.SaveTo"
            ))
        }
        let variants = model.transcribeAgainModels
        let choosable = jobs.filter { model.batchJobCanChangeModel($0.id) }
        if variants.count > 1, !choosable.isEmpty {
            let choosableIDs = Set(choosable.map(\.id))
            let picks = Set(choosable.map(\.model))
            let online = choosable.contains { model.batchJobServiceName($0.id) != nil }
            let choices = QueueModelChoices(
                model: model, variants: variants, current: picks.count == 1 && !online ? picks.first : nil,
                choose: { model.setBatchJobsModel(choosableIDs, to: $0) }
            )
            items.append(MenuActionItem(
                id: "model", title: Text("Model"), submenu: AnyView(choices), leaf: "Row.ContextMenuItem.Model"
            ))
        }
        if !waiting.isEmpty {
            items.append(MenuActionItem(id: "remove", title: Text("Remove"), isDestructive: true, leaf: "Row.ContextMenuItem.Remove") {
                model.deleteBatchJobs(Set(waiting.map(\.id)))
            })
        }
        if !running.isEmpty {
            items.append(MenuActionItem(id: "cancel", title: Text("Cancel"), isDestructive: true, leaf: "Row.ContextMenuItem.Cancel") {
                model.deleteBatchJobs(Set(running.map(\.id)))
            })
        }
        var tail: [MenuActionItem] = []
        if model.batchJobs.contains(where: { $0.status == .pending || $0.status == .transcribing }) {
            tail.append(MenuActionItem(
                id: "cancelAll", title: Text("Cancel All…"), isDestructive: true, leaf: "Row.ContextMenuItem.CancelAll", perform: cancelAll
            ))
        }
        return [items, tail]
    }
}

/// A queue row for VoiceOver: Show Menu opens the row's menu, and the Actions rotor lists its items.
struct QueueRowAccessibility: ViewModifier {
    let model: AppModel
    let jobID: BatchJob.ID
    let cancelAll: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityActions { QueueRowActionButtons(model: model, jobID: jobID, cancelAll: cancelAll) }
            .accessibilityAction(.showMenu) {
                let menu = QueueRowMenu(model: model, ids: [jobID], cancelAll: cancelAll).menuIcons().environment(model)
                AccessibilityMenu.popUp(NSHostingMenu(rootView: menu))
            }
    }
}

/// Its own view so the queue is read when VoiceOver asks for the actions, not on every pass of the list.
struct QueueRowActionButtons: View {
    let model: AppModel
    let jobID: BatchJob.ID
    let cancelAll: () -> Void

    var body: some View {
        OrderedActionButtons(items: Array(QueueRowMenu.groups(model: model, ids: [jobID], cancelAll: cancelAll).joined()))
    }
}

enum QueueCopy {
    static func cancelAllTitle(_ count: Int, bundle: Bundle = .main) -> String {
        count == 1
            ? String(localized: "Cancel 1 transcription?", bundle: bundle)
            : String(localized: "Cancel \(count) transcriptions?", bundle: bundle)
    }

    static func paused(_ count: Int, locale: Locale = AppFormat.locale) -> String {
        switch count {
        case 0: String(localized: "Queue paused. New files wait until you resume.", locale: locale)
        case 1: String(localized: "Queue paused. 1 file waits until you resume.", locale: locale)
        default: String(localized: "Queue paused. \(count) files wait until you resume.", locale: locale)
        }
    }

    static func waiting(_ count: Int, locale: Locale = AppFormat.locale) -> String {
        count == 1
            ? String(localized: "1 file is waiting to start.", locale: locale)
            : String(localized: "\(count) files are waiting to start.", locale: locale)
    }

    /// Beside Combine as One Conversation…, for the files of one intake.
    static func conversationOffer(_ count: Int, bundle: Bundle = .main) -> String {
        String(localized: "These \(count) files each get a transcript. One file per speaker?", bundle: bundle)
    }
}

struct QueueListMenusPublisher: View {
    @Binding var sort: QueueView.SortOption

    var body: some View {
        Color.clear.focusedSceneValue(\.pageListMenus, .queue(sort: $sort))
    }
}
