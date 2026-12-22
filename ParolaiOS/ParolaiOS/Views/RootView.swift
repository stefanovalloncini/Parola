import SwiftUI
import ParolaCore
import Combine

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var zoomNamespace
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
        Group {
            if hSize == .regular {
                splitView
            } else {
                stackView
            }
        }
        .cellularDownloadPrompt(
            model.downloadGate,
            isEnabled: !(showingSettings || showingRecording || showingTrash || showingLiveCaptions)
        )
        .sheet(isPresented: $showingSettings) {
            SettingsSheet()
                .presentationDetents([.large])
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
        }
        .sheet(isPresented: $showingTrash) {
            RecentlyDeletedView()
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showingLiveCaptions) {
            LiveCaptionsSheet().environment(model)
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
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.lastError != nil },
                set: { if !$0 { model.lastError = nil } }
            ),
            presenting: model.lastError
        ) { _ in
            Button("OK", role: .cancel) { model.lastError = nil }
        } message: { error in
            Text(error)
        }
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

    private var libraryColumn: some View {
        VStack(spacing: 0) {
            DictationSessionBanner(dictation: model.dictation)
                .animation(reduceMotion ? DS.Motion.crossfade : DS.Motion.takeEntry, value: model.dictation.isActive)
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
                zoomNamespace: zoomNamespace,
                actions: .init(
                    record: startRecording,
                    importFile: { showingImporter = true },
                    openSettings: { showingSettings = true }
                )
            )
        }
        .navigationTitle("Library")
        .toolbar { toolbarItems }
        .searchable(when: !model.libraryEntries.isEmpty, text: $searchText, prompt: "Search transcripts")
        .onChange(of: searchText) { _, newValue in model.search(newValue) }
    }

    private var stackView: some View {
        NavigationStack {
            libraryColumn
                .navigationDestination(item: $selectedEntry) { id in
                    TranscriptDetailView(entryID: id)
                        .id(id)
                        .zoomTransition(sourceID: id, in: zoomNamespace, enabled: !reduceMotion)
                }
        }
    }

    private var splitView: some View {
        NavigationSplitView {
            libraryColumn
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
    private var toolbarItems: some ToolbarContent {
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
        DefaultToolbarItem(kind: .search, placement: .bottomBar)
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            newMenu
        }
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

    private var newMenu: some View {
        Menu {
            Button { startRecording() } label: { Label("Record", systemImage: "mic") }
            Button { showingImporter = true } label: { Label("Import File…", systemImage: "doc") }
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.glassProminent)
        .tint(DS.Color.accentFill)
        .accessibilityLabel(Text("New"))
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
