import SwiftUI
import ParolaCore

struct ContentRoutes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var landingNamespace
    @State private var shownRouteID: RouteID?

    var body: some View {
        routedContent
            .onChange(of: model.pendingExport) { _, spec in
                if let spec {
                    model.performExport(spec)
                    model.pendingExport = nil
                }
            }
    }

    private var routedContent: some View {
        ZStack {
            content
                .id(model.route)
                .transition(.opacity)
        }
        .animation(
            Self.routeAnimation(from: shownRouteID, to: routeID, landing: model.routeLandsTake, reduceMotion: reduceMotion),
            value: routeID
        )
        .onChange(of: routeID, initial: true) { _, shown in shownRouteID = shown }
        .environment(\.stageLanding, landingNamespace)
        .environment(\.arrivesFromStage, shownRouteID == .stage && routeID != .stage)
        .overlay(alignment: .bottomTrailing) {
            if routeID == .library { ModelDownloadCard().padding(DS.Spacing.medium) }
        }
        .overlayPreferenceValue(ToastAnchorKey.self) { anchor in
            ToastLayer(anchor: anchor)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.route {
        case .batch:
            BatchView()
        case .queue:
            QueueView()
        case .statistics:
            StatisticsView()
        case .recentlyDeleted:
            MacRecentlyDeletedView()
        case .recording:
            StageRoute(library: libraryPage(browses: true), phasePage: phaseContent)
        case .transcript:
            transcriptPage
        }
    }

    /// Outside the identity the list and the panes take turns under: results replacing a transcript mid-query must not rebuild the field.
    private var transcriptPage: some View {
        ZStack {
            transcriptContent
                .id(routeID)
                .transition(.opacity)
        }
        .toolbarSearch(text: pageSearch, chips: pageChips, for: .transcript)
    }

    /// The Dictations page's History part keeps a query of its own.
    private var pageSearch: Binding<String> { model.showsDictationHistory ? historySearch : librarySearch }

    private var librarySearch: Binding<String> {
        Binding(get: { model.searchFieldText }, set: { model.typeInSearchField($0) })
    }

    private var pageChips: Binding<[SearchFieldChip]> {
        guard !model.showsDictationHistory else { return .constant([]) }
        return Binding(get: { model.searchFieldChips }, set: { model.setSearchFieldChips($0) })
    }

    private var historySearch: Binding<String> {
        Binding(get: { model.dictationHistoryQuery }, set: { model.dictationHistoryQuery = $0 })
    }

    private var routeID: RouteID { Self.routeID(for: model) }

    /// A take landing off its Stage takes the landing's time, a crossfade under Reduce Motion; every other page change switches at once, as the system's apps do.
    static func routeAnimation(from shown: RouteID?, to next: RouteID, landing: Bool, reduceMotion: Bool) -> Animation? {
        if shown == .stage, next != .stage, landing { return reduceMotion ? DS.Motion.crossfade : DS.Motion.takeLanding }
        return nil
    }

    /// Coarse on purpose: one case per library filter keeps the list's identity across a category switch.
    static func routeID(for model: AppModel) -> RouteID {
        switch model.route {
        case .batch: return .batch
        case .queue: return .queue
        case .statistics: return .statistics
        case .recentlyDeleted: return .recentlyDeleted
        case .recording: return .stage
        case .transcript:
            return model.isBrowsingLibrary ? .library : .phase
        }
    }

    enum RouteID: Hashable {
        case batch
        case queue
        case statistics
        case recentlyDeleted
        case stage
        case library
        case phase
    }

    @ViewBuilder
    private var transcriptContent: some View {
        if showsLibraryBrowse {
            libraryBrowseList
        } else {
            phaseContent
        }
    }

    private var phaseContent: some View {
        ZStack {
            phaseView
                .id(phaseViewID)
                .transition(Self.phaseTransition(for: phaseViewID))
        }
        .animation(.easeInOut(duration: 0.3), value: phaseViewID)
    }

    @ViewBuilder
    private var phaseView: some View {
        switch model.transcriptRoutePhase {
        case .idle:
            libraryPage(browses: true)
        case .downloadingModel(let name, let progress):
            ProgressPane(title: "Downloading \(AppModel.modelLabel(name))", progress: progress)
        case .loadingModel(let name):
            ProgressPane(title: "Loading \(AppModel.modelLabel(name))…", progress: nil)
        case .fetchingLink(let title, let progress, let converting):
            ProgressPane(
                title: model.isFetchingCaptions ? LocalizedStringKey("Fetching captions…") : Self.fetchingTitle(title, converting: converting),
                progress: progress
            )
        case .transcribing(let file):
            LiveTranscribingPane(file: file)
        case .ready:
            if model.transcript != nil {
                TranscriptPane()
            } else {
                libraryPage(browses: true)
            }
        case .failed:
            libraryPage(browses: true)
        }
    }

    private static func fetchingTitle(_ videoTitle: String?, converting: Bool) -> LocalizedStringKey {
        guard let videoTitle else { return "Downloading audio…" }
        return converting ? "Preparing \(videoTitle)…" : "Downloading \(videoTitle)"
    }

    private var phaseViewID: Int { Self.phaseViewID(for: model) }

    /// The live words go at once: fading out under the finished page, their box collapses with the text spilling from it.
    private static func phaseTransition(for id: Int) -> AnyTransition {
        id == livePaneID ? .asymmetric(insertion: .opacity, removal: .identity) : .opacity
    }

    private static let livePaneID = 3

    static func phaseViewID(for model: AppModel) -> Int {
        switch model.transcriptRoutePhase {
        case .idle: 0
        case .downloadingModel: 1
        case .loadingModel: 2
        case .transcribing: livePaneID
        case .ready: 5
        case .failed: 6
        case .fetchingLink: 8
        }
    }

    private var showsLibraryBrowse: Bool {
        model.isBrowsingLibrary
    }

    /// One call site on purpose: an `if` per case would give each branch its own identity and tear the List down on every sidebar move.
    private var libraryBrowseList: some View {
        libraryPage(browses: LibraryListContent.showsBrowseList(
            hasTranscript: model.hasTranscript, failed: model.transcriptRouteFailed
        ))
    }

    private func libraryPage(browses: Bool) -> some View {
        LibraryListView(
            category: model.libraryFilter, folder: model.folderFilter, browses: browses,
            searchRanking: model.searchRanking, link: model.searchLink
        )
    }

    /// The run the Stage shows while its take transcribes; nil once that run lets go, even before the take's save lands.
    static func stageTranscription(for model: AppModel) -> AppModel.TakeTranscription? {
        guard let take = model.recording, take.isTranscribing, let run = model.takeTranscription,
              run.takeID == take.takeID else { return nil }
        return run
    }

    /// The Stage is the page on screen, with the session's take on it.
    static func stageIsUp(_ model: AppModel) -> Bool {
        guard model.route == .recording, let take = model.recording else { return false }
        return stageShows(take, model: model)
    }

    /// The Stage holds a take from its count-in until it lands: through its transcription while the run reports to it, through a failure until it is dismissed, and past its landing while the notepad has the keyboard.
    static func stageShows(_ take: RecordingSession, model: AppModel) -> Bool {
        switch take.state {
        case .arming, .recording, .paused, .finishing, .failed: true
        case .transcribing: take.waitsForNotepad || stageTranscription(for: model) != nil
        case .done: take.waitsForNotepad
        }
    }
}

/// The take's page, read here rather than in `ContentRoutes`, which a title typed or a marker set would otherwise redraw whole.
private struct StageRoute<Library: View, PhasePage: View>: View {
    @Environment(AppModel.self) private var model
    let library: Library
    /// What the transcript page shows: the Stage hands over to it once a take's run lets go, before its save lands the take.
    let phasePage: PhasePage

    var body: some View {
        if let take = model.recording, ContentRoutes.stageShows(take, model: model) {
            // One Stage per take: its count-in hands the same page on, and a take started over a failed one gets a new page.
            StagePage(take: take)
                .id(take.takeID)
        } else if model.recording?.isTranscribing == true {
            phasePage
        } else {
            library
        }
    }
}

/// The toast host over the page, centred on the column the page names, or on the detail column when it names none.
private struct ToastLayer: View {
    let anchor: ToastAnchorValue?

    nonisolated static let aboveBandInset: CGFloat = DS.Spacing.regular

    var body: some View {
        GeometryReader { proxy in
            let column = anchor.map { proxy[$0.bounds] } ?? CGRect(origin: .zero, size: proxy.size)
            let above = anchor?.sitsAbove == true
            ToastHost(bottomInset: above ? Self.aboveBandInset : ToastHost.bottomInset)
                .frame(width: column.width, height: above ? column.minY : proxy.size.height, alignment: .bottom)
                .offset(x: column.minX)
        }
    }
}

/// Owns the route's only reads of the per-partial properties, which arrive several times a second.
/// Reading them from `ContentRoutes` instead would invalidate the whole detail column each time.
private struct LiveTranscribingPane: View {
    @Environment(AppModel.self) private var model
    let file: URL

    var body: some View {
        TranscribingPane(
            file: file,
            name: model.linkRunTitle.flatMap { $0.file == file ? $0.title : nil } ?? model.rerunEntryTitle,
            partial: model.filePartialText,
            progress: model.fileTranscribeFraction,
            etaProgress: model.fileEtaFraction,
            preparing: model.filePreparingFraction,
            expectsPartials: model.activeEngineStreamsPartials,
            stage: model.fileTranscribeStage
        )
    }
}

struct HideToolbarTitleIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}
