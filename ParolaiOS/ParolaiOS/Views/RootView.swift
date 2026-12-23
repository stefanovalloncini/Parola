import SwiftUI
import ParolaCore
import Combine

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var zoomNamespace
    /// Follows `hSize`, but not while a transcript is open in a narrow window: the layouts are different views, so a switch closes its sheets and loses what was typed.
    @State private var layoutSize: UserInterfaceSizeClass?
    @State private var selectedEntry: LibraryEntry.ID?
    @State private var category: EntryCategory?
    @State private var sort: LibrarySort = .newestFirst
    @State private var showingSettings = false
    @State private var showingRecording = false
    @State private var chooseModelAfterRecording = false
    @State private var showingImporter = false
    @State private var showingTrash = false
    @State private var showingLiveCaptions = false
    @State private var searchText = ""

    var body: some View {
        ZStack {
            if (layoutSize ?? hSize) == .regular {
                splitView
            } else {
                stackView
            }
        }
        .onChange(of: hSize, initial: true) { _, _ in followWidth() }
        .onChange(of: selectedEntry) { _, _ in followWidth() }
        .cellularDownloadPrompt(
            model.downloadGate,
            isEnabled: !(showingSettings || showingRecording || showingTrash || showingLiveCaptions)
        )
        .sheet(isPresented: $showingSettings) {
            SettingsSheet()
                .presentationDetents([.large])
                .failureAlert()
        }
        .sheet(isPresented: $showingRecording, onDismiss: {
            if chooseModelAfterRecording {
                chooseModelAfterRecording = false
                showingSettings = true
            }
        }) {
            RecordingSheet(onChooseModel: {
                chooseModelAfterRecording = true
                showingRecording = false
            })
            .presentationDetents([.large])
            .failureAlert(.quietSheet)
        }
        .sheet(isPresented: $showingTrash) {
            RecentlyDeletedView()
                .presentationDetents([.large])
                .failureAlert()
        }
        .sheet(isPresented: $showingLiveCaptions) {
            LiveCaptionsSheet().environment(model)
                .failureAlert(.quietSheet)
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.audio, .movie],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.coordinator.startFileTranscription(at: url) }
            case .failure(let error):
                model.coordinator.reportFileImportFailure(error)
            }
        }
        .failureAlert(.root)
        .onAppear {
            showingLiveCaptions = model.widgets.liveCaptionsOpen
            openPendingEntry()
        }
        .sensoryFeedback(.success, trigger: model.coordinator.savedTakes) { _, saved in saved > 0 }
        .onChange(of: model.widgets.liveCaptionsOpen) { _, open in showingLiveCaptions = open }
        .onChange(of: showingLiveCaptions) { _, open in model.widgets.liveCaptionsOpen = open }
        .onChange(of: model.pendingOpenEntryID) { _, _ in openPendingEntry() }
        .onChange(of: model.libraryRevision) { _, _ in
            if let id = selectedEntry, model.deletedEntries.contains(where: { $0.id == id }) { selectedEntry = nil }
            if model.libraryEntries.isEmpty {
                searchText = ""
                category = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parolaStartRecording)) { _ in
            startRecording()
        }
        .onAppear {
            if model.coordinator.isRecordingSessionActive { showingRecording = true }
        }
    }

    private func followWidth() {
        guard layoutSize != hSize else { return }
        if selectedEntry != nil {
            if layoutSize == .compact { return }
            model.playback.keepPlace()
        }
        layoutSize = hSize
    }

    private func openPendingEntry() {
        guard let id = model.pendingOpenEntryID else { return }
        model.pendingOpenEntryID = nil
        Task {
            guard let loaded = try? await model.library.load(id), loaded.entry.deletedAt == nil else { return }
            selectedEntry = id
        }
    }

    private func startRecording() {
        showingRecording = true
        model.coordinator.startRecording()
    }

    private func libraryColumn(isSidebar: Bool) -> some View {
        VStack(spacing: 0) {
            #if PAROLA_KEYBOARD
            DictationSessionBanner(dictation: model.dictation)
                .animation(reduceMotion ? DS.Motion.crossfade : DS.Motion.takeEntry, value: model.dictation.isActive)
            #endif
            StatusBanner(phase: model.coordinator.phase, name: model.coordinator.runName, dismiss: { model.coordinator.reset() })
                .animation(reduceMotion ? DS.Motion.crossfade : DS.Motion.takeEntry, value: model.coordinator.phase)
            if let note = model.backgroundRuns.foregroundOnlyNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Layout.screenMargin)
                    .padding(.top, DS.Spacing.small)
            }
            LibraryListView(
                selection: $selectedEntry,
                category: $category,
                sort: sort,
                isSidebar: isSidebar,
                zoomNamespace: zoomNamespace,
                actions: .init(
                    record: startRecording,
                    importFile: { showingImporter = true },
                    openSettings: { showingSettings = true }
                )
            )
        }
        .navigationTitle("Library")
        .toolbar { toolbarItems(isSidebar: isSidebar) }
        .searchable(
            when: !model.libraryEntries.isEmpty,
            text: $searchText,
            // The library loads after the first draw, and a sidebar shows a field that comes late only in its bar's drawer.
            placement: isSidebar ? .navigationBarDrawer(displayMode: .always) : .automatic,
            prompt: "Search transcripts"
        )
        .onChange(of: searchText) { _, newValue in model.search(newValue) }
    }

    private var stackView: some View {
        NavigationStack {
            libraryColumn(isSidebar: false)
                .navigationDestination(item: $selectedEntry) { id in
                    TranscriptDetailView(entryID: id)
                        .id(id)
                        .zoomTransition(sourceID: id, in: zoomNamespace, enabled: !reduceMotion)
                }
        }
    }

    private var splitView: some View {
        NavigationSplitView {
            libraryColumn(isSidebar: true)
                // At the system's own width the title is cut in German and French.
                .navigationSplitViewColumnWidth(min: 360, ideal: 380, max: 420)
        } detail: {
            if let id = selectedEntry {
                TranscriptDetailView(entryID: id, onClosed: { selectedEntry = nil })
                    .id(id)
            } else {
                ContentUnavailableView(
                    "root.picktranscript",
                    systemImage: "waveform",
                    description: Text("root.picktranscript.body")
                )
            }
        }
    }

    @ToolbarContentBuilder
    private func toolbarItems(isSidebar: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { showingSettings = true }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showingLiveCaptions = true } label: { Image(systemName: "captions.bubble") }
                .accessibilityLabel(Text("Live Captions"))
            if !model.libraryEntries.isEmpty || !model.deletedEntries.isEmpty {
                moreMenu
            }
        }
        if !isSidebar { DefaultToolbarItem(kind: .search, placement: .bottomBar) }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button("Import File…", systemImage: "plus") { showingImporter = true }
        }
        ToolbarSpacer(.fixed, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            recordButton(side: isSidebar ? 36 : 44)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private var moreMenu: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(LibrarySort.allCases) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
            if !model.labels.known.isEmpty {
                Picker(selection: Bindable(model.labels).filter) {
                    Text("All Labels").tag(String?.none)
                    ForEach(model.labels.known, id: \.self) { name in
                        TintMenuLabel(title: Text(verbatim: name), tint: model.labels.tint(of: name)).tag(String?.some(name))
                    }
                } label: {
                    Label("Labels", systemImage: "tag")
                }
                .pickerStyle(.menu)
            }
            Divider()
            Button { showingTrash = true } label: {
                Label("Recently Deleted", systemImage: "trash")
                if !model.deletedEntries.isEmpty {
                    Text("\(model.deletedEntries.count) items")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text("More"))
    }

    private func recordButton(side: CGFloat) -> some View {
        Button(action: startRecording) {
            Image(systemName: "mic.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(DS.Color.onAccent)
                .frame(width: side, height: side)
                .glassEffect(.regular.tint(DS.Color.recordingFill).interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Record"))
    }
}

private extension View {
    @ViewBuilder
    func zoomTransition(sourceID: some Hashable, in namespace: Namespace.ID, enabled: Bool) -> some View {
        if enabled {
            navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}
