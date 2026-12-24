import SwiftUI
import AVKit
import ParolaCore

/// A player's picture and nothing else: no controls of its own, and a double-click handed to `onDoubleClick`.
final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()
    var onDoubleClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer = playerLayer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            onDoubleClick()
            return
        }
        super.mouseDown(with: event)
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    var onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: PlayerLayerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.onDoubleClick = onDoubleClick
    }
}

/// The video, 16:9 on the reading column above the media band, at most 38 % of the pane's height.
struct VideoPanel: View {
    let player: AVPlayer
    let hasTranslation: Bool
    let columnHeight: ColumnHeight
    let hide: () -> Void

    @Environment(AppModel.self) private var model
    @AppStorage(VideoCaptionsSetting.key, store: DefaultsStore.current) private var captionsShown = true
    @State private var hovering = false

    var body: some View {
        PlayerSurface(player: player) { model.enterFullscreenVideo() }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay(alignment: .bottom) {
                if captionsShown {
                    GeometryReader { geo in
                        VideoCaptionLayer(
                            playback: model.playback,
                            translation: { model.transcript?.translation?.segments },
                            videoWidth: geo.size.width
                        )
                        .frame(maxWidth: geo.size.width * 0.9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, DS.Spacing.small)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: DS.Spacing.small) {
                    overlayButton(captionsShown ? "captions.bubble.fill" : "captions.bubble", label: captionsShown ? "Hide Captions" : "Show Captions") {
                        captionsShown.toggle()
                    }
                    .contextMenu { VideoCaptionOptions() }
                    .axLeaf("Video.Button.Captions")
                    overlayButton("arrow.up.left.and.arrow.down.right.circle.fill", label: "Full Screen Video", help: "Full Screen Video (⌃⌘F)") {
                        model.enterFullscreenVideo()
                    }
                    .axLeaf("Video.Button.FullScreen")
                    overlayButton("chevron.up.circle.fill", label: "Hide Video", action: hide)
                        .axLeaf("Video.Button.Hide")
                }
                .padding(DS.Spacing.small)
                .opacity(hovering || model.voiceOverIsRunning ? 1 : 0)
            }
            .frame(maxHeight: columnHeight.value * 0.38)
            .onHover { hovering = $0 }
            .padding(.vertical, DS.Spacing.regular)
            .onReadingColumn(hasTranslation: hasTranslation)
    }

    private func overlayButton(_ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.55))
        }
        .buttonStyle(WashOverButtonStyle(tinted: true))
        .help(help ?? label)
        .accessibilityLabel(label)
    }
}

/// Stands where the video was while it is hidden; the whole strip brings it back.
struct VideoHiddenStrip: View {
    let hasTranslation: Bool
    let show: () -> Void

    var body: some View {
        TranscriptBand(hasTranslation: hasTranslation) {
            Button(action: show) {
                HStack(spacing: DS.Spacing.small) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 13))
                        .accessibilityHidden(true)
                    Text("Video hidden")
                        .font(DS.Font.secondary)
                    Spacer(minLength: DS.Spacing.small)
                    Text("Show")
                        .font(DS.Font.bodyStrong)
                        .foregroundStyle(DS.Color.accentInk)
                }
                .foregroundStyle(DS.Color.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .help("Show Video")
            .accessibilityLabel("Show Video")
            .axLeaf("Video.Strip.Show")
        }
    }
}

struct AssumedLanguageNote: View {
    let text: String
    var hasTranslation = false
    var icon = "globe.badge.chevron.backward"
    var axID = "Transcript.Label.AssumedLanguage"

    var body: some View {
        TranscriptBand(height: nil, minHeight: DS.Layout.transcriptBand, hasTranslation: hasTranslation) {
            Label {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 13))
            }
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .padding(.vertical, DS.Spacing.small)
            .axLeaf(axID)
        }
    }
}

/// Favorites Only is on: the one strip that says why the list is short, and the way out of it.
struct FavoritesBand: View {
    var hasTranslation = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.selectedEntryFavorites.count
        let message = count == 1 ? String(localized: "Showing 1 favorite") : String(localized: "Showing \(count) favorites")
        TranscriptBand(hasTranslation: hasTranslation) {
            HStack(spacing: DS.Spacing.small) {
                Image(systemName: "star.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Color.accentInk)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                Spacer(minLength: DS.Spacing.small)
                Button("Show All") { model.favoritesOnly = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .axLeaf("Favorites.Button.ShowAll")
            }
        }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
        .axLeaf("Strip.Favorites")
    }
}

private struct BandKinds: Equatable {
    var find: Bool
    var favorites: Bool
    var translation: Bool
    var language: Bool
    var speakers = false
    var skippedAudio = false
    var audioDeleted = false
}

enum TranscriptDisplayMode: String, CaseIterable, Identifiable {
    case transcript
    case segments
    var id: String { rawValue }
}

struct TranscriptPane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.arrivesFromStage) private var arrivesFromStage
    @Environment(AppModel.self) private var model
    @Environment(TranscriptComparison.self) private var comparison: TranscriptComparison?
    @AppStorage(InspectorVisibility.preferenceKey, store: DefaultsStore.current) private var inspectorVisible: Bool = true
    // Persisted: the pane is rebuilt on every phase and route change, and the ask has to outlive that.
    @AppStorage(InspectorVisibility.forcedAtNarrowWidthKey, store: DefaultsStore.current)
    private var inspectorForcedAtNarrowWidth = false
    @State private var paneIsNarrow = false
    @State private var lastPaneWidth = LastPaneWidth()
    @State private var columnHeight = ColumnHeight()
    @State private var titleInToolbar = false

    private var displayMode: TranscriptDisplayMode {
        model.settings.transcriptDisplayMode
    }

    private var isRunning: Bool { model.transcriptRoutePhase.isRun }
    private var host: TranscriptHost { isRunning ? .run(model) : .main(model) }

    var body: some View {
        let _ = BodyProbe.hit("TranscriptPane", model)
        transcriptColumn
            .frame(minWidth: MainWindowLayout.pageFloor, maxWidth: .infinity, minHeight: MainWindowLayout.pageHeightFloor, maxHeight: .infinity)
            .inspector(isPresented: inspectorPresented) {
                Group {
                    if isRunning { RunInspector() } else { TranscriptInspector() }
                }
                    .headerBand()
                    .toolbar {
                        if showsInspector {
                            ToolbarItem(placement: .primaryAction) {
                                InspectorToolbarToggle()
                            }
                        }
                    }
                    .inspectorColumnWidth(MainWindowLayout.inspectorWidth)
            }
            // Read after the inspector, this is the whole pane with the column open or not, so hiding it can't re-widen the pane into a loop.
            // Mid-slide the pane reads up to 300 pt too wide, which would clear a column forced open at a narrow width.
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                if model.fitsMainWindow(frame) { applyPaneWidth(frame.width) }
            }
            .onChange(of: showsInspector, initial: true) { _, shown in
                model.transcriptInspectorShown = shown
            }
            // AppKit can post the drag's end while the window still reads as in a live resize.
            .onReceive(LiveResize.didEnd) { _ in
                if let width = lastPaneWidth.value { applyPaneWidth(width, resizing: false) }
            }
            .task {
                model.refreshAIAvailability()
                _ = await model.translationCoordinator.supportedTargets()
            }
            .axBranch("Transcript")
    }

    private var transcriptColumn: some View {
        VStack(spacing: 0) {
            transcriptBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if comparing == nil, !isRunning { bands }
                }
                .arrivesAfterTheStage(model.routeLandsTake && arrivesFromStage)

            Group {
                if let player = model.player, model.hasVideo {
                    if model.videoStripShows {
                        VideoHiddenStrip(hasTranslation: model.transcript?.translation != nil) { model.settings.hidesVideo = false }
                    } else {
                        VideoPanel(player: player, hasTranslation: model.transcript?.translation != nil, columnHeight: columnHeight) {
                            model.settings.hidesVideo = true
                        }
                    }
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : DS.Motion.resize, value: model.settings.hidesVideo)

            if model.player != nil {
                MediaBar(
                    playback: model.playback,
                    chapters: isRunning ? [] : model.smartChapters,
                    flags: isRunning ? [] : model.selectedEntryFlags,
                    onFlag: model.canAddFlags && !isRunning ? { model.addFlagAtPlayhead() } : nil,
                    hasTranslation: model.transcript?.translation != nil && !isRunning,
                    quietsPlay: model.readingIsOfShownEntry,
                    find: isRunning ? nil : model.mediaBarFind,
                    speakerHost: isRunning ? nil : .main(model),
                    showsRunReach: isRunning
                )
                .stageLandingDestination(.band)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnHeight.value = $0 }
        .onPreferenceChange(TranscriptTitleAwayKey.self) { titleInToolbar = $0 }
        .toolbar {
            // Only while it shows: an idle item beside the inspector's separator pulls the other items off the right edge.
            if model.toolbarFit.titleFits, titleInToolbar {
                ToolbarItem(placement: .principal) {
                    CompactPageTitle(
                        title: TranscriptTitleBlock.parts(of: model.transcriptHeaderTitle).name,
                        count: nil,
                        isShown: $titleInToolbar,
                        hidden: false
                    )
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .modifier(TranscriptMenuPopovers())
    }

    private var bands: some View {
        let hasTranslation = model.transcript?.translation != nil
        let kinds = BandKinds(
            find: model.transcriptFindBarShows,
            favorites: model.favoritesOnly && model.transcriptPaneMode == .transcript,
            translation: TranslationStrip.shows(model),
            language: model.assumedLanguageNotice != nil,
            speakers: model.speakersSkippedNotice != nil,
            skippedAudio: model.skippedAudioNotice != nil,
            audioDeleted: model.selectedEntryAudioDeletedAt != nil
        )
        return VStack(spacing: 0) {
            if kinds.find {
                FindBar(
                    find: model.find,
                    replace: FindReplaceActions(replaceCurrent: model.replaceCurrentMatch, replaceAll: model.replaceAllMatches),
                    hasTranslation: hasTranslation
                )
                .bandTransition(reduceMotion: reduceMotion)
            }
            if kinds.favorites {
                FavoritesBand(hasTranslation: hasTranslation)
                    .bandTransition(reduceMotion: reduceMotion)
            }
            if kinds.translation {
                TranslationStrip(hasTranslation: hasTranslation)
                    .bandTransition(reduceMotion: reduceMotion)
            }
            if let notice = model.assumedLanguageNotice {
                AssumedLanguageNote(text: notice, hasTranslation: hasTranslation)
                    .bandTransition(reduceMotion: reduceMotion)
            }
            if let notice = model.speakersSkippedNotice {
                AssumedLanguageNote(
                    text: notice, hasTranslation: hasTranslation,
                    icon: "person.2.slash", axID: "Transcript.Label.SpeakersSkipped"
                )
                .bandTransition(reduceMotion: reduceMotion)
            }
            if let notice = model.skippedAudioNotice {
                AssumedLanguageNote(
                    text: notice, hasTranslation: hasTranslation,
                    icon: "waveform.badge.exclamationmark", axID: "Transcript.Label.SkippedAudio"
                )
                .bandTransition(reduceMotion: reduceMotion)
            }
            if let deleted = model.selectedEntryAudioDeletedAt {
                AssumedLanguageNote(
                    text: AppModel.audioDeletedNote(on: deleted), hasTranslation: hasTranslation,
                    icon: "speaker.slash", axID: "Transcript.Label.AudioDeleted"
                )
                .bandTransition(reduceMotion: reduceMotion)
            }
        }
        .animation(reduceMotion ? nil : DS.Motion.route, value: kinds)
    }

    /// Compare with Previous, while it shows this entry.
    private var comparing: TranscriptComparison? {
        isRunning ? nil : comparison.flatMap { $0.isShowing(model.selectedEntryID) ? $0 : nil }
    }

    @ViewBuilder
    private var transcriptBody: some View {
        if let comparing {
            TranscriptCompareView(comparison: comparing)
        } else {
            paneBody
        }
    }

    @ViewBuilder
    private var paneBody: some View {
        switch isRunning ? .transcript : model.transcriptPaneMode {
        case .summary:
            SummaryPane()
        case .chat:
            ChatPane()
        case .notes:
            if let entryID = model.selectedEntryID {
                NotesPane(entryID: entryID, model: model).id(entryID)
            }
        case .transcript:
            if model.transcriptIsEmpty, !model.isEditingTranscriptText, !isRunning {
                EmptyTranscriptPane()
            } else {
                Group {
                    switch displayMode {
                    case .segments:
                        SegmentsScroll(host: host)
                    case .transcript:
                        if model.isEditingTranscriptText, !isRunning {
                            TranscriptEditorPane(host: .main(model))
                        } else {
                            ContinuousTranscriptView(host: host)
                        }
                    }
                }
                .background(DS.Palette.page)
                .findMarks(model.find)
            }
        }
    }

    private var showsInspector: Bool {
        InspectorVisibility.isVisible(
            preference: inspectorVisible,
            forcedAtNarrowWidth: inspectorForcedAtNarrowWidth,
            isNarrow: paneIsNarrow
        )
    }

    private var inspectorPresented: Binding<Bool> {
        // The split view reports false on its own at odd moments; only the toggle and View ▸ Hide Inspector may write the preference.
        Binding(get: { showsInspector }, set: { _ in })
    }

    private func applyPaneWidth(_ width: CGFloat, resizing: Bool = LiveResize.isActive) {
        lastPaneWidth.value = width
        let narrow = InspectorVisibility.isNarrow(paneWidth: width, wasNarrow: paneIsNarrow, resizing: resizing)
        if paneIsNarrow != narrow { paneIsNarrow = narrow }
        if model.transcriptPaneIsNarrow != narrow { model.transcriptPaneIsNarrow = narrow }
        if !narrow, inspectorForcedAtNarrowWidth { inspectorForcedAtNarrowWidth = false }
    }
}

/// The pane's last width, read again when a drag to size ends; a plain box, so writing it redraws nothing.
private final class LastPaneWidth {
    var value: CGFloat?
}

/// The transcript column's height, kept out of the pane's state: a resize redraws the video panel that reads it, not the whole pane.
@MainActor
@Observable
final class ColumnHeight {
    var value: CGFloat = 600
}
