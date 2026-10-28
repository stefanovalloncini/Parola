import SwiftUI
import AVKit
import ParolaCore

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.updatesNowPlayingInfoCenter = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

/// The video, 16:9 on the reading column above the media band, at most 38 % of the pane's height.
struct VideoPanel: View {
    let player: AVPlayer
    let hasTranslation: Bool
    let maxHeight: CGFloat

    var body: some View {
        PlayerSurface(player: player)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.regular, style: .continuous))
            .frame(maxHeight: maxHeight)
            .padding(.vertical, DS.Spacing.regular)
            .onReadingColumn(hasTranslation: hasTranslation)
    }
}

struct AssumedLanguageNote: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        } icon: {
            Image(systemName: "globe.badge.chevron.backward")
        }
        .font(DS.Font.secondary)
        .foregroundStyle(DS.Color.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
        .axLeaf("Transcript.Label.AssumedLanguage")
    }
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
    @AppStorage(InspectorVisibility.preferenceKey, store: DefaultsStore.current) private var inspectorVisible: Bool = true
    // Persisted: the pane is rebuilt on every phase and route change, and the ask has to outlive that.
    @AppStorage(InspectorVisibility.forcedAtNarrowWidthKey, store: DefaultsStore.current)
    private var inspectorForcedAtNarrowWidth = false
    @State private var paneIsNarrow = false
    @State private var columnHeight: CGFloat = 600

    private var displayMode: TranscriptDisplayMode {
        model.transcriptDisplayMode
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.transcriptFindBarShows {
                FindBar(
                    find: model.find,
                    replace: FindReplaceActions(replaceCurrent: model.replaceCurrentMatch, replaceAll: model.replaceAllMatches)
                )
            }

            // Not an HSplitView: it lays its panes out at their combined minimum and overflows a narrow window.
            HStack(spacing: 0) {
                transcriptColumn
                    .frame(minWidth: MainWindowLayout.transcriptMinWidth, maxWidth: .infinity)

                if showsInspector {
                    Divider()
                    TranscriptInspector()
                        .frame(width: MainWindowLayout.inspectorWidth)
                }
            }
            // Measured on the whole pane, not the reading column, so hiding the inspector can't re-widen it into a loop.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                applyPaneWidth(width)
            }
        }
        .task {
            model.refreshAIAvailability()
            _ = await model.translationCoordinator.supportedTargets()
        }
        .axBranch("Transcript")
    }

    private var transcriptColumn: some View {
        VStack(spacing: 0) {
            if let notice = model.assumedLanguageNotice {
                AssumedLanguageNote(text: notice)
                Divider()
            }

            if TranslationStrip.shows(model.translationState) {
                TranslationStrip()
                Divider()
            }

            transcriptBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .arrivesAfterTheStage(model.routeLandsTake && arrivesFromStage)

            if model.hasVideo, let player = model.player {
                VideoPanel(player: player, hasTranslation: model.transcript?.translation != nil, maxHeight: columnHeight * 0.38)
            }

            if model.player != nil {
                MediaBar(
                    playback: model.playback,
                    chapters: model.smartChapters,
                    hasTranslation: model.transcript?.translation != nil,
                    quietsPlay: model.readingIsOfShownEntry
                )
                .stageLandingDestination(.band)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnHeight = $0 }
        .modifier(TranscriptMenuPopovers())
    }

    @ViewBuilder
    private var transcriptBody: some View {
        switch model.transcriptPaneMode {
        case .summary:
            SummaryPane()
        case .chat:
            ChatPane()
        case .transcript:
            if model.transcriptIsEmpty {
                EmptyTranscriptPane()
            } else {
                switch displayMode {
                case .segments:
                    SegmentsScroll(host: .main(model))
                case .transcript:
                    ContinuousTranscriptView(host: .main(model))
                }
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

    private func applyPaneWidth(_ width: CGFloat) {
        let narrow = width < MainWindowLayout.inspectorCollapseWidth
        if paneIsNarrow != narrow { paneIsNarrow = narrow }
        if model.transcriptPaneIsNarrow != narrow { model.transcriptPaneIsNarrow = narrow }
        if !narrow, inspectorForcedAtNarrowWidth { inspectorForcedAtNarrowWidth = false }
    }
}
