import AppKit
import SwiftUI
import ParolaCore

/// A library transcript in a window of its own: read-only, with its own player and its own search.
struct EntryWindowView: View {
    let entryID: LibraryEntry.ID?

    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session: EntryWindowSession?
    @State private var showsEditHint = false
    @State private var hintTask: Task<Void, Never>?
    @State private var pageDrawsItsTop = false

    var body: some View {
        Group {
            if let entryID, let session {
                loaded(entryID: entryID, session: session)
            } else {
                EntryViewerNotice(
                    icon: "doc.text.magnifyingglass",
                    message: "This transcript is no longer in your library."
                )
                .id(model.themeRevision)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        // onAppear, not task: it is synchronous, so it always pairs with the onDisappear that
        // releases the session. A window opened and closed in the same tick left one registered.
        .onAppear { adoptSession() }
        .onChange(of: entryID) { _, _ in adoptSession() }
        // initial: a window opens already key, and the commands have to know that before focus moves again.
        .onChange(of: controlActiveState, initial: true) { _, state in
            guard let entryID else { return }
            model.entryWindowKeyChanged(entryID, isKey: state == .key)
        }
        .onChange(of: model.libraryVersion) { _, _ in session?.reloadIfEntryChanged() }
        .onDisappear {
            hintTask?.cancel()
            if let entryID { model.quickSearch.windowClosed(entryID) }
            guard let session else { return }
            model.releaseEntryWindow(session)
        }
    }

    /// The chrome is rebuilt for a theme change; the transcript column repaints in place so it keeps its scroll.
    private func loaded(entryID: LibraryEntry.ID, session: EntryWindowSession) -> some View {
        VStack(spacing: 0) {
            transcriptColumn(session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { bands(entryID: entryID, session: session) }
            if session.playback.player != nil {
                MediaBar(
                    playback: session.playback,
                    chapters: session.transcript?.chapterList ?? [],
                    flags: session.flags,
                    hasTranslation: session.transcript?.translation != nil,
                    find: session.find,
                    speakerHost: .viewer(session)
                )
                .id(model.themeRevision)
            }
        }
        .headerBand()
        .onPreferenceChange(HeaderBandPageKey.self) { pageDrawsItsTop = $0 }
        .toolbarBackgroundVisibility(pageDrawsItsTop ? .hidden : .automatic, for: .windowToolbar)
        .inspector(isPresented: Binding(get: { session.showsInfo }, set: { session.showsInfo = $0 })) {
            EntryViewerInfo(session: session)
                .inspectorColumnWidth(
                    min: DS.Layout.inspectorMinWidth, ideal: DS.Layout.inspectorWidth, max: DS.Layout.inspectorMaxWidth
                )
        }
        .animation(reduceMotion ? nil : DS.Motion.route, value: showsEditHint)
        .onChange(of: session.editHintRequests) { _, _ in flashEditHint() }
        .overlay { QuickSearchOverlay(host: .entry(entryID)) }
        .navigationTitle(session.title)
        .navigationSubtitle(subtitle(session))
        .toolbar { toolbar(entryID: entryID, session: session) }
        .background(WindowCloseReporter(onWindow: { session.window = $0 }) { model.releaseEntryWindow(session) })
        .sheet(item: Binding(
            get: { model.readAloud.voicePrompt.flatMap { $0.origin == .entryWindow(entryID) ? $0 : nil } },
            set: { if $0 == nil { model.dismissVoicePrompt() } }
        )) { prompt in
            ReadAloudVoiceSheet(prompt: prompt)
        }
        .axBranch("EntryWindow.\(entryID)")
    }

    private func bands(entryID: LibraryEntry.ID, session: EntryWindowSession) -> some View {
        VStack(spacing: 0) {
            if session.find.isOpen {
                FindBar(find: session.find, replace: nil, hasTranslation: session.transcript?.translation != nil)
                    .id(model.themeRevision)
                    .bandTransition(reduceMotion: reduceMotion)
            }
            if showsEditHint {
                TranscriptBand(hasTranslation: session.transcript?.translation != nil) {
                    HStack(spacing: DS.Spacing.small) {
                        Text("Edit in the main window.")
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .axLeaf("Label.EditHint")
                        Spacer(minLength: DS.Spacing.small)
                        Button("Open in Main Window") { model.openInMainWindow(entryID) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .axLeaf("Button.EditHintOpenInMainWindow")
                    }
                }
                .onHover { inside in if inside { hintTask?.cancel() } else { flashEditHint() } }
                .bandTransition(reduceMotion: reduceMotion)
            }
            if let deleted = session.entry?.audioDeletedAt {
                AssumedLanguageNote(
                    text: AppModel.audioDeletedNote(on: deleted), hasTranslation: session.transcript?.translation != nil,
                    icon: "speaker.slash", axID: "Transcript.Label.AudioDeleted"
                )
                .id(model.themeRevision)
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.route, value: session.find.isOpen)
    }

    @ToolbarContentBuilder
    private func toolbar(entryID: LibraryEntry.ID, session: EntryWindowSession) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { session.find.toggle() } label: {
                Label("Find in this transcript", systemImage: "magnifyingglass")
            }
            .help("Find in this transcript (⌘F)")
            .axLeaf("Button.Search")

            Button { Task { await session.copyTranscript() } } label: {
                Label("Copy Transcript", systemImage: "doc.on.doc")
            }
            .disabled(session.transcript == nil)
            .help("Copy Transcript")
            .axLeaf("Button.CopyTranscript")

            Button { model.openInMainWindow(entryID) } label: {
                Label("Open in Main Window", systemImage: "macwindow")
            }
            .help("Open in Main Window")
            .axLeaf("Button.OpenInMainWindow")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button { session.showsInfo.toggle() } label: {
                Label("Info", systemImage: "sidebar.trailing")
            }
            .help(session.showsInfo ? "Hide info" : "Show info")
            .axLeaf("Toggle.Info")
        }
    }

    private func subtitle(_ session: EntryWindowSession) -> String {
        TranscriptMeta.line(
            createdAt: session.entry?.createdAt,
            seconds: session.durationSeconds,
            speakers: session.speakers.count,
            language: session.transcript?.language,
            fileName: session.entry.flatMap { LibraryEntryDisplay.fileNameBehindAITitle(of: $0, showsAITitle: model.settings.showAITitles) }
        )
    }

    @ViewBuilder
    private func transcriptColumn(_ session: EntryWindowSession) -> some View {
        if session.isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.loadFailed {
            EntryViewerNotice(
                icon: "exclamationmark.triangle",
                message: "This transcript is no longer in your library."
            )
            .id(model.themeRevision)
        } else if session.transcript?.segments.isEmpty ?? true {
            EntryViewerNotice(icon: "text.alignleft", message: "This transcript has no text.")
                .id(model.themeRevision)
        } else {
            Group {
                switch model.settings.transcriptDisplayMode {
                case .segments: SegmentsScroll(host: .viewer(session))
                case .transcript: ContinuousTranscriptView(host: .viewer(session))
                }
            }
            .findMarks(session.find)
        }
    }

    private func adoptSession() {
        guard let entryID else {
            session = nil
            return
        }
        guard session?.entryID != entryID else { return }
        if let session { model.releaseEntryWindow(session) }
        session = model.entryWindowSession(for: entryID)
    }

    private func flashEditHint() {
        showsEditHint = true
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            showsEditHint = false
        }
    }
}

struct EntryViewerNotice: View {
    let icon: String
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: DS.Spacing.small) {
            Image(systemName: icon)
                .font(DS.Font.title)
                .foregroundStyle(DS.Color.secondaryText)
            Text(message)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(DS.Spacing.large)
    }
}

/// Reports the window's close: SwiftUI's `onDisappear` can trail a window teardown, and the player has to stop with it.
struct WindowCloseReporter: NSViewRepresentable {
    var onWindow: @MainActor (NSWindow) -> Void = { _ in }
    let onClose: @MainActor @Sendable () -> Void

    func makeNSView(context: Context) -> NSView {
        CloseReportingView(onWindow: onWindow, onClose: onClose)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class CloseReportingView: NSView {
        private let onWindow: @MainActor (NSWindow) -> Void
        private let onClose: @MainActor @Sendable () -> Void
        private var observer: (any NSObjectProtocol)?

        init(onWindow: @escaping @MainActor (NSWindow) -> Void, onClose: @escaping @MainActor @Sendable () -> Void) {
            self.onWindow = onWindow
            self.onClose = onClose
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            onWindow(window)
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [onClose] _ in
                Task { @MainActor in onClose() }
            }
        }
    }
}
