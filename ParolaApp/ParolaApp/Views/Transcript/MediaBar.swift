import SwiftUI
import AVKit
import ParolaCore

enum PlaybackSpeed {
    static let all: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0]

    static func label(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))×" : "\(value)×"
    }

    static func step(from rate: Double, faster: Bool) -> Double? {
        faster ? all.first { $0 > rate + 0.001 } : all.last { $0 < rate - 0.001 }
    }
}

/// One skip step wherever a transport shows, the same the Playback menu and ⌘←/⌘→ take.
enum PlaybackSkip {
    case back, forward

    var seconds: Double { self == .back ? -5 : 5 }

    var symbol: String { self == .back ? "gobackward.5" : "goforward.5" }

    var label: String {
        self == .back ? String(localized: "Back 5 seconds") : String(localized: "Forward 5 seconds")
    }

    var help: String {
        self == .back ? String(localized: "Back 5 seconds (⌘←)") : String(localized: "Forward 5 seconds (⌘→)")
    }
}

/// Next and previous segment wear one glyph pair wherever they show.
enum SegmentStep {
    case previous, next

    var symbol: String { self == .next ? "forward.fill" : "backward.fill" }
}

struct PlaybackSkipButton: View {
    let skip: PlaybackSkip
    var side: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: skip.symbol)
                .font(.system(size: 15))
                .foregroundStyle(DS.Color.primaryText)
        }
        .buttonStyle(GlyphButtonStyle(side: side, form: .circle))
        .help(skip.help)
        .accessibilityLabel(skip.label)
    }
}

/// Play and pause in one circle for every transport; `quiet` hands the accent to another transport on screen.
struct PlayPauseButton: View {
    let isPlaying: Bool
    var side: CGFloat = 28
    var glyph: SwiftUI.Font = .system(size: 12, weight: .semibold)
    var quiet = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(glyph)
                .foregroundStyle(quiet ? DS.Color.primaryText : DS.Color.onAccent)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: side, height: side)
                .background(Circle().fill(quiet ? DS.Palette.pillFill : DS.Color.accentFill))
                .contentShape(Circle())
        }
        .buttonStyle(WashOverButtonStyle(tinted: !quiet))
        .help(isPlaying ? "Pause" : "Play")
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// The player under the text: one opaque band whose controls sit on the reading column's edges.
struct MediaBar: View {
    let playback: TranscriptPlayback
    var chapters: [Chapter] = []
    var flags: [EntryFlag] = []
    /// Drops a flag at the playhead; nil in a window that leaves the document alone.
    var onFlag: (() -> Void)?
    var flagHelp: LocalizedStringKey = "Add Flag (M)"
    var hasTranslation = false
    var quietsPlay = false
    var find: TranscriptFinder?
    /// The window whose speaker colours and filter the band under the track wears; nil leaves the band out.
    var speakerHost: TranscriptHost?
    /// A run is writing this recording's text: the track shows how far it has got.
    var showsRunReach = false

    @Environment(AppModel.self) private var model
    @State private var scrubbingTo: Double?
    @State private var columnWidth: CGFloat = .infinity
    @State private var preview = FramePreviewer()
    @State private var loudness: (source: LoudnessSource, peaks: LoudnessPeaks)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("mediaBarShowsRemaining", store: DefaultsStore.current) private var showsRemaining = false

    static let height = DS.Layout.mediaBand
    static let hidesTimesBelow: CGFloat = 460
    static let hidesSkipsBelow: CGFloat = 380
    nonisolated static let bandSpace = "mediaBand"

    private var previewSource: FramePreviewSource {
        _ = playback.player
        return FramePreviewSource(url: model.hasVideo ? playback.installedURL : nil, install: playback.installs)
    }

    private var loudnessMedia: URL? {
        _ = playback.player
        return EntryLoudness.bundle(of: playback.installedURL) == nil ? nil : playback.installedURL
    }

    var body: some View {
        let _ = BodyProbe.hit("MediaBar", model)
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                transport
                PlaybackProgressView(
                    playback: playback,
                    scrubbingTo: $scrubbingTo,
                    chapters: chapters,
                    flags: flags,
                    bandWidth: columnWidth,
                    preview: model.hasVideo ? preview : nil,
                    find: find,
                    loudness: shownLoudness,
                    speakerPaint: speakerHost.map { SpeakerBandPaint(host: $0, displayMode: model.settings.transcriptDisplayMode) },
                    showsRunReach: showsRunReach
                )
                .padding(.horizontal, DS.Spacing.regular)
                if columnWidth >= Self.hidesTimesBelow {
                    PlaybackReadout(playback: playback, scrubbingTo: scrubbingTo, showsRemaining: $showsRemaining) {
                        model.copyTime(of: playback)
                    }
                    .padding(.trailing, DS.Spacing.regular)
                }
                options
            }
            .frame(height: 36)
        }
        .coordinateSpace(.named(Self.bandSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
        .task(id: previewSource) { preview.attach(url: previewSource.url) }
        .task(id: loudnessSource) { await loadLoudness() }
        .onReadingColumn(hasTranslation: hasTranslation)
        .frame(height: Self.height)
        .background(DS.Palette.band)
        .overlay(alignment: .top) { BandHairline() }
        .toastAnchor(above: true)
    }

    private struct LoudnessSource: Equatable {
        let media: URL
        let install: Int
    }

    private var loudnessSource: LoudnessSource? {
        loudnessMedia.map { LoudnessSource(media: $0, install: playback.installs) }
    }

    /// New audio under the same URL shows the hairline until its own peaks arrive; another entry may show its kept ones at once.
    private var shownLoudness: LoudnessPeaks? {
        guard let source = loudnessSource else { return nil }
        if let loudness, loudness.source.media == source.media {
            return loudness.source == source ? loudness.peaks : nil
        }
        return model.loudness.shown(for: source.media)
    }

    private func loadLoudness() async {
        guard let source = loudnessSource else { return }
        if let kept = await model.loudness.cached(for: source.media) {
            guard !Task.isCancelled else { return }
            loudness = (source, kept)
            return
        }
        guard let peaks = await model.loudness.peaks(for: source.media), !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { loudness = (source, peaks) }
    }

    private var transport: some View {
        HStack(spacing: 2) {
            if columnWidth >= Self.hidesSkipsBelow {
                PlaybackSkipButton(skip: .back) { playback.skip(by: PlaybackSkip.back.seconds) }
                    .accessibilityIdentifier("transcript.player.skipBack")
                    .axLeaf("MediaBar.Button.SkipBack")
            }

            PlayPauseButton(isPlaying: playback.isPlaying, quiet: quietsPlay) { playback.togglePlayPause() }
                .accessibilityIdentifier("transcript.player.playPause")
                .axLeaf("MediaBar.Button.PlayPause")

            if columnWidth >= Self.hidesSkipsBelow {
                PlaybackSkipButton(skip: .forward) { playback.skip(by: PlaybackSkip.forward.seconds) }
                    .accessibilityIdentifier("transcript.player.skipForward")
                    .axLeaf("MediaBar.Button.SkipForward")
            }
        }
        .padding(4)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private var options: some View {
        HStack(spacing: 2) {
            if let onFlag {
                flagButton(onFlag)
            }
            skipSilencesButton
            speedMenu
        }
        .padding(.horizontal, 4)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private func flagButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "flag")
                .font(.system(size: 14))
                .foregroundStyle(DS.Color.primaryText)
        }
        .buttonStyle(GlyphButtonStyle(width: 28, height: 28, form: .circle))
        .disabled(playback.player == nil)
        .help(flagHelp)
        .accessibilityLabel("Add Flag")
        .accessibilityIdentifier("transcript.player.flag")
        .axLeaf("MediaBar.Button.Flag")
    }

    private var skipSilencesButton: some View {
        let isOn = model.settings.skipSilences
        return Button { model.settings.skipSilences.toggle() } label: {
            Image(systemName: "waveform.badge.minus")
                .font(.system(size: 14))
                .foregroundStyle(isOn ? DS.Color.onAccent : DS.Color.primaryText)
        }
        .buttonStyle(GlyphButtonStyle(width: 28, height: 28, selectedFill: isOn ? DS.Color.accentFill : nil, form: .circle))
        .help(isOn ? "Skip silences (on)" : "Skip silences")
        .accessibilityLabel("Skip silences")
        .accessibilityValue(isOn ? "On" : "Off")
        .axLeaf("MediaBar.Button.SkipSilences")
    }

    private var speedMenu: some View {
        PlaybackSpeedMenu(playback: playback)
    }
}

/// The speed and Skip Silences, behind a label that reads the speed.
struct PlaybackSpeedMenu: View {
    let playback: TranscriptPlayback

    @Environment(AppModel.self) private var model

    var body: some View {
        let rate = playback.rate
        Menu {
            ForEach(PlaybackSpeed.all, id: \.self) { s in
                Toggle(isOn: Binding(get: { abs(s - rate) < 0.001 }, set: { _ in playback.setRate(s) })) {
                    Text(verbatim: PlaybackSpeed.label(s))
                }
            }
            Divider()
            Toggle("Skip Silences", isOn: Binding(get: { model.settings.skipSilences }, set: { model.settings.skipSilences = $0 }))
        } label: {
            Text(PlaybackSpeed.label(rate))
                .font(DS.Font.bodyStrong)
                .monospacedDigit()
                .foregroundStyle(abs(rate - 1) < 0.001 ? DS.Color.primaryText : DS.Color.accentInk)
                .frame(minWidth: 32)
        }
        .menuStyle(.button)
        .buttonStyle(SpeedMenuButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback speed")
        .accessibilityLabel("Playback speed")
        .accessibilityValue(PlaybackSpeed.label(rate))
        .accessibilityIdentifier("transcript.player.speed")
        .axLeaf("MediaBar.Menu.Speed")
    }
}

struct BandHairline: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        DS.Palette.divider
            .frame(height: 1 / displayScale)
            .accessibilityHidden(true)
    }
}

private struct SpeedMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: Configuration

        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, DS.Spacing.small)
                .frame(height: 28)
                .background(Capsule().fill(configuration.isPressed ? GlyphButtonAppearance.pressedFill : (hovering ? GlyphButtonAppearance.hoverFill : .clear)))
                .contentShape(Capsule())
                .rowStateAnimation(hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct PlaybackProgressView: View {
    let playback: TranscriptPlayback
    @Binding var scrubbingTo: Double?
    var chapters: [Chapter] = []
    var flags: [EntryFlag] = []
    var style: ScrubberTrack.Style = .band
    var bandWidth: CGFloat?
    var preview: FramePreviewer?
    var find: TranscriptFinder?
    var loudness: LoudnessPeaks?
    /// Draws who speaks when under the track; nil leaves the band out.
    var speakerPaint: SpeakerBandPaint?
    var showsRunReach = false

    @Environment(AppModel.self) private var model

    var body: some View {
        let speakers = speakerPaint == nil ? [] : playback.speakerSpans
        ScrubberTrack(
            progress: scrubbingTo ?? playback.currentTime,
            duration: playback.durationSeconds,
            chapters: chapters,
            flags: flags,
            segments: playback.segments,
            style: style,
            bandWidth: bandWidth,
            preview: preview,
            loudness: loudness,
            speakers: speakers,
            speakerPaint: speakerPaint ?? SpeakerBandPaint(),
            showsRunReach: showsRunReach,
            glide: playback.isPlaying && scrubbingTo == nil ? .linear(duration: 0.2 / max(playback.rate, 0.25)) : nil,
            onScrub: { target in
                scrubbingTo = target
                playback.scrub(to: target)
            },
            onCommit: { target in
                playback.finishScrub(at: target)
                scrubbingTo = nil
            }
        )
        .accessibilityIdentifier("transcript.player.scrub")
        .accessibilityAction(named: Text("Copy Time")) { model.copyTime(of: playback) }
        .overlay(alignment: .topLeading) {
            if style == .band, let find {
                let below = ScrubberTrack.showsSpeakers(speakers, style: style, duration: playback.durationSeconds)
                FindScrubberStrip(find: find, duration: playback.durationSeconds, inset: style.travelInset, top: style.height(showsSpeakers: below))
            }
        }
    }

    static func timeLabel(current: Double, total: Double) -> String {
        "\(format(current)) / \(format(total))"
    }

    static func format(_ t: Double) -> String {
        let total = Int(max(0, t.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// "12:34 / 35:34": the playhead in primary ink, the length in secondary. A click on the playhead copies it, one on the length
/// swaps it for the time left, and a landing take's clock shrinks into it.
private struct PlaybackReadout: View {
    let playback: TranscriptPlayback
    let scrubbingTo: Double?
    @Binding var showsRemaining: Bool
    let copyTime: () -> Void
    @State private var overTime = false
    @State private var overLength = false

    var body: some View {
        let total = playback.durationSeconds
        let current = scrubbingTo ?? playback.currentTime
        let length = showsRemaining
            ? "\u{2212}" + PlaybackProgressView.format(max(0, total - current))
            : PlaybackProgressView.format(total)
        ZStack(alignment: .trailing) {
            Text(verbatim: Self.widest(total: total, showsRemaining: showsRemaining)).hidden()
            HStack(spacing: 0) {
                Text(verbatim: PlaybackProgressView.format(current))
                    .foregroundStyle(DS.Color.primaryText)
                    .contentShape(Rectangle())
                    .background {
                        RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                            .fill(overTime ? DS.Palette.surfaceHover : .clear)
                            .padding(.horizontal, -3)
                            .padding(.vertical, -2)
                    }
                    .rowStateAnimation(overTime)
                    .onHover { overTime = $0 }
                    .onTapGesture(perform: copyTime)
                    .help("Copy Time")
                    .tip(.copyTime, when: total > 0, arrowEdge: .top)
                Text(verbatim: " / " + length)
                    .foregroundStyle(overLength ? DS.Color.primaryText : DS.Color.secondaryText)
                    .contentShape(Rectangle())
                    .rowStateAnimation(overLength)
                    .onHover { overLength = $0 }
                    .onTapGesture { showsRemaining.toggle() }
                    .help(showsRemaining ? "Show the full length" : "Show the time left")
            }
        }
        .font(DS.Font.secondaryDigits)
        .lineLimit(1)
        .fixedSize()
        .stageLandingDestination(.time)
        .accessibilityHidden(true)
    }

    /// Every digit as wide as the next, so the readout keeps one width and the track doesn't shift as the time passes.
    private static func widest(total: Double, showsRemaining: Bool) -> String {
        let digits = String(PlaybackProgressView.format(total).map { $0.isNumber ? "8" : $0 })
        return digits + " / " + (showsRemaining ? "\u{2212}" : "") + digits
    }
}

/// The playhead's time, then the duration on its own, which a landing take's clock shrinks into.
struct PlaybackTimeLabel: View {
    let playback: TranscriptPlayback
    let scrubbingTo: Double?

    var body: some View {
        let current = scrubbingTo ?? playback.currentTime
        let total = playback.durationSeconds
        HStack(spacing: 0) {
            Text(verbatim: PlaybackProgressView.format(current) + " / ")
            Text(verbatim: PlaybackProgressView.format(total))
        }
        .font(DS.Font.secondaryDigits)
        .foregroundStyle(DS.Color.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: PlaybackProgressView.timeLabel(current: current, total: total)))
    }
}

struct ScrubberTrack: View {
    enum Style {
        case band
        case compact

        var hitHeight: CGFloat { self == .band ? 24 : 12 }
        var track: CGFloat { self == .band ? 4 : 3 }
        var knob: CGFloat { self == .band ? 14 : 10 }
        /// The knob's centre stops this far from each end, so the knob stays inside the track.
        var travelInset: CGFloat { knob / 2 }
        var hairlineHeight: CGFloat { self == .band ? 12 : 8 }
        var tallestBar: CGFloat { 18 }
        var playheadHeight: CGFloat { 22 }
        var flagOverBars: CGFloat { 4 }
        /// The speaker band's middle sits this far under the track's, 2 pt clear of the tallest bar.
        var speakerBandDrop: CGFloat { self == .band ? tallestBar / 2 + 2 + speakerBandHeight / 2 : hitHeight / 2 - speakerBandHeight / 2 - 1 }
        var speakerBandHeight: CGFloat { self == .band ? 3 : 2 }
        static let barWidth: CGFloat = 2
        static let barGap: CGFloat = 1
        /// The hit area grows this much above and below while the speaker band shows, so the bars stay put and the band stays clickable.
        static let speakerLane: CGFloat = 4

        func height(showsSpeakers: Bool) -> CGFloat {
            hitHeight + (showsSpeakers && self == .band ? 2 * Self.speakerLane : 0)
        }

        /// The speaker band's top edge at the middle of the track, where its tip points.
        var speakerBandTop: UnitPoint {
            let height = height(showsSpeakers: true)
            return UnitPoint(x: 0.5, y: (height / 2 + speakerBandDrop - speakerBandHeight / 2) / height)
        }
    }

    let progress: Double
    let duration: Double
    var chapters: [Chapter] = []
    var flags: [EntryFlag] = []
    var segments: [TranscriptSegment] = []
    var style: Style = .band
    /// The band the track sits in is this wide, so the bubble can stay inside it.
    var bandWidth: CGFloat?
    var preview: FramePreviewer?
    /// The recording's loudness, drawn as bars in place of the hairline; the compact style ignores it.
    var loudness: LoudnessPeaks?
    /// Who speaks when, drawn as a band under the track.
    var speakers: [SpeakerSpan] = []
    var speakerPaint = SpeakerBandPaint()
    /// Fills the track as far as a run's text has got, lighter than what has been played.
    var showsRunReach = false
    /// How the playhead moves to a new `progress`; set while playing, so the 0.2 s ticks read as one steady slide.
    var glide: Animation?
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging: Bool = false
    @State private var hoverX: CGFloat?
    @State private var bandLeading: CGFloat = 0
    @State private var barMemo = LoudnessBarMemo()

    static let bubbleMargin: CGFloat = 8
    static let barGrey = 0.20
    static let barGreyIncreased = 0.30
    static let reachGrey = 0.30

    static func barCount(width: CGFloat, inset: CGFloat) -> Int {
        max(0, Int((width - 2 * inset + Style.barGap) / (Style.barWidth + Style.barGap)))
    }

    static func knobCentre(ratio: Double, width: CGFloat, inset: CGFloat) -> CGFloat {
        inset + CGFloat(min(max(0, ratio), 1)) * max(0, width - 2 * inset)
    }

    static func ratio(atX x: CGFloat, width: CGFloat, inset: CGFloat) -> Double {
        let span = width - 2 * inset
        guard span > 0 else { return 0 }
        return Double(min(max(0, (x - inset) / span), 1))
    }

    static func stepped(_ progress: Double, by delta: Double, duration: Double) -> Double {
        min(max(0, progress + delta), duration)
    }

    static func spokenPosition(progress: Double, duration: Double) -> String {
        String(localized: "\(PlaybackProgressView.format(progress)) of \(PlaybackProgressView.format(duration))")
    }

    nonisolated static func chapterTitle(at time: Double, in chapters: [Chapter]) -> String? {
        chapters.filter { $0.start <= time }.max { $0.start < $1.start }?.title
    }

    static func showsSpeakers(_ spans: [SpeakerSpan], style: Style, duration: Double) -> Bool {
        duration > 0 && !spans.isEmpty
    }

    var body: some View {
        let _ = BodyProbe.hit("ScrubberTrack", model)
        let showsSpeakers = Self.showsSpeakers(speakers, style: style, duration: duration)
        GeometryReader { geo in
            let width = geo.size.width
            let inset = style.travelInset
            let ratio = duration > 0 ? min(1, max(0, progress / duration)) : 0
            let knobX = Self.knobCentre(ratio: ratio, width: width, inset: inset)
            let hoverRatio = hoverX.map { Self.ratio(atX: $0, width: width, inset: inset) }
            let hoverSpot = hoverRatio.map { Self.knobCentre(ratio: $0, width: width, inset: inset) }
            let spot = isDragging ? knobX : hoverSpot
            let bubbleTime = isDragging ? progress : hoverRatio.map { $0 * duration }
            let showsBubble = style == .band && duration > 0 && width > 0 && spot != nil
            let showsKnob = duration > 0 && (style == .band || isDragging || hoverX != nil)

            let bars = style == .band && duration > 0
                ? loudness.map { barMemo.heights($0, duration: duration, count: Self.barCount(width: width, inset: inset)) }
                : nil
            let gaps = gapFractions(width: width, inset: inset)

            ZStack(alignment: .leading) {
                if let bars {
                    ZStack(alignment: .leading) {
                        LoudnessBars(heights: bars, gaps: gaps, inset: inset, tallest: style.tallestBar, color: Color.primary.opacity(contrast == .increased ? Self.barGreyIncreased : Self.barGrey))
                            .equatable()
                        if showsRunReach {
                            LoudnessBars(heights: bars, gaps: gaps, inset: inset, tallest: style.tallestBar, color: Color.primary.opacity(Self.reachGrey))
                                .equatable()
                                .mask(alignment: .leading) { RunReach(width: width, inset: inset) }
                        }
                        LoudnessBars(heights: bars, gaps: gaps, inset: inset, tallest: style.tallestBar, color: DS.Color.accentFill)
                            .equatable()
                            .mask(alignment: .leading) { Rectangle().frame(width: ratio > 0 ? knobX : 0) }
                    }
                    .frame(width: width, height: style.tallestBar)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                } else {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(contrast == .increased ? 0.30 : 0.14))
                        if showsRunReach {
                            Capsule().fill(Color.primary.opacity(Self.reachGrey)).mask(alignment: .leading) { RunReach(width: width, inset: inset) }
                        }
                        Capsule().fill(DS.Color.accentFill).frame(width: ratio > 0 ? knobX : 0)
                    }
                    .frame(height: style.track)
                    .mask { ChapterGapMask(ratios: gaps).equatable() }
                }

                if showsSpeakers {
                    SpeakerBand(spans: speakers, duration: duration, width: width, inset: inset, paint: speakerPaint, increasedContrast: contrast == .increased)
                        .equatable()
                        .frame(width: width, height: style.speakerBandHeight)
                        .offset(y: style.speakerBandDrop)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if style == .band, !flags.isEmpty {
                    FlagTicks(ratios: flagFractions(width: width, inset: inset), color: DS.Palette.warning)
                        .equatable()
                        .frame(width: width, height: bars == nil ? style.hairlineHeight : style.flagOverBars)
                        .offset(y: bars == nil ? 0 : -(style.tallestBar + style.flagOverBars) / 2 - 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                if style == .band, !isDragging, duration > 0, let x = hoverSpot {
                    Capsule()
                        .fill(DS.Color.primaryText.opacity(0.55))
                        .frame(width: 1.5, height: bars == nil ? style.hairlineHeight : style.tallestBar)
                        .offset(x: x - 0.75)
                        .allowsHitTesting(false)
                }

                if bars == nil {
                    Circle()
                        .fill(.white)
                        .overlay(Circle().strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : Color.black.opacity(0.12), lineWidth: contrast == .increased ? 1 : 0.5))
                        .frame(width: style.knob, height: style.knob)
                        .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                        .offset(x: knobX - style.knob / 2)
                        .opacity(showsKnob ? 1 : 0)
                } else {
                    Capsule()
                        .fill(DS.Color.primaryText)
                        .frame(width: 2, height: style.playheadHeight)
                        .offset(x: knobX - 1)
                        .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : glide, value: progress)
            .frame(width: width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, width > 0 else { return }
                        isDragging = true
                        let target = Self.ratio(atX: value.location.x, width: width, inset: inset) * duration
                        onScrub(target)
                        preview?.request(at: target)
                    }
                    .onEnded { value in
                        guard duration > 0, width > 0 else { return }
                        onCommit(Self.ratio(atX: value.location.x, width: width, inset: inset) * duration)
                        isDragging = false
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverX = point.x
                    if duration > 0, width > 0 {
                        preview?.request(at: Self.ratio(atX: point.x, width: width, inset: inset) * duration)
                    }
                case .ended:
                    hoverX = nil
                    preview?.release()
                }
            }
            .overlay(alignment: .topLeading) {
                if showsBubble, let spot, let bubbleTime {
                    let hover = ScrubberHover(time: bubbleTime, chapters: chapters, segments: segments, speakers: showsSpeakers ? speakers : [])
                    let showsFrame = preview != nil
                    let cardWidth = ScrubberBubble.width(for: hover, showsFrame: showsFrame)
                    let room = bubbleRoom(width: width)
                    let left = min(max(spot - cardWidth / 2, room.lowerBound), max(room.lowerBound, room.upperBound - cardWidth))
                    BubblePlacement(left: left, top: showsSpeakers ? Style.speakerLane : 0) {
                        ScrubberBubble(
                            hover: hover, frame: preview?.image, showsFrame: showsFrame, notchX: spot - left,
                            paint: showsSpeakers ? speakerPaint : nil
                        )
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: showsBubble)
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: showsKnob)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            bandWidth == nil ? 0 : proxy.frame(in: .named(MediaBar.bandSpace)).minX
        } action: { bandLeading = $0 }
        .frame(height: style.height(showsSpeakers: showsSpeakers))
        .disabled(duration <= 0)
        .accessibilityElement()
        .accessibilityLabel(Text("Playback position"))
        .accessibilityValue(Text(verbatim: Self.spokenPosition(progress: progress, duration: duration)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = step(by: PlaybackSkip.forward.seconds)
            case .decrement: _ = step(by: PlaybackSkip.back.seconds)
            @unknown default: break
            }
        }
        .focusable(duration > 0, interactions: .activate)
        .onKeyPress(.leftArrow) { step(by: PlaybackSkip.back.seconds) }
        .onKeyPress(.rightArrow) { step(by: PlaybackSkip.forward.seconds) }
        .tip(.speakerBand, when: showsSpeakers && style == .band, arrowEdge: .top, attachment: .point(style.speakerBandTop))
    }

    private func gapFractions(width: CGFloat, inset: CGFloat) -> [Double] {
        guard style == .band, duration > 0, width > 0 else { return [] }
        return chapters.map { $0.start / duration }.filter { $0 > 0.002 && $0 < 0.998 }.sorted()
            .map { Double(Self.knobCentre(ratio: $0, width: width, inset: inset) / width) }
    }

    private func flagFractions(width: CGFloat, inset: CGFloat) -> [Double] {
        Self.flagFractions(flags.map(\.time), duration: duration, width: width, inset: inset)
    }

    /// Each flag's place along the track as a share of its width, on the knob's travel so a tick sits under the knob at its time.
    static func flagFractions(_ times: [Double], duration: Double, width: CGFloat, inset: CGFloat) -> [Double] {
        guard duration > 0, width > 0 else { return [] }
        return times.map { Double(knobCentre(ratio: $0 / duration, width: width, inset: inset) / width) }
    }

    /// Where the bubble's left edge may sit, in the track's own coordinates: inside the band when it is known, else over the track.
    private func bubbleRoom(width: CGFloat) -> ClosedRange<CGFloat> {
        guard let bandWidth, bandWidth.isFinite else { return 0...max(0, width) }
        let lower = Self.bubbleMargin - bandLeading
        return lower...max(lower, bandWidth - bandLeading - Self.bubbleMargin)
    }

    private func step(by delta: Double) -> KeyPress.Result {
        guard duration > 0 else { return .ignored }
        onCommit(Self.stepped(progress, by: delta, duration: duration))
        return .handled
    }
}

/// The share of a track a run's text has reached. The one part of the player that reads the progress, so the rest isn't drawn again with it.
struct RunReach: View {
    let width: CGFloat
    let inset: CGFloat

    @Environment(AppModel.self) private var model

    var body: some View {
        let share = Self.share(phase: model.transcriptRoutePhase, stage: model.fileTranscribeStage, fraction: model.fileTranscribeFraction)
        Rectangle()
            .frame(width: share > 0 ? ScrubberTrack.knobCentre(ratio: share, width: width, inset: inset) : 0)
    }

    /// The later steps count something else, and by then the text is whole.
    static func share(phase: AppModel.Phase, stage: TranscribeStage?, fraction: Double?) -> Double {
        guard case .transcribing = phase else { return 0 }
        return switch stage {
        case .preparingAudio: 0
        case .transcribing, .mixingTracks, nil: fraction ?? 0
        case .checkingSignOffs, .checkingLanguages, .detectingSpeakers: 1
        }
    }
}

/// Cuts a 2 pt gap at each chapter start; equatable so the pointer's moves don't redraw it.
private struct ChapterGapMask: View, Equatable {
    let ratios: [Double]

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            context.blendMode = .clear
            for ratio in ratios {
                let x = (size.width * ratio).rounded()
                context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.black))
            }
        }
    }
}

/// The bar heights for one width, worked out when the peaks, the duration or the bar count change and not per frame.
@MainActor
final class LoudnessBarMemo {
    private var key: (peaks: LoudnessPeaks, duration: Double, count: Int)?
    private var heights: [Double] = []

    func heights(_ peaks: LoudnessPeaks, duration: Double, count: Int) -> [Double] {
        if let key, key.count == count, key.duration == duration, key.peaks == peaks { return heights }
        heights = peaks.barHeights(count: count, duration: duration)
        key = (peaks, duration, count)
        return heights
    }
}

/// One rounded upright bar per slice of time on the knob's travel, silence as a dot, none at a chapter start; equatable so the playhead's moves don't redraw it.
struct LoudnessBars: View, Equatable {
    let heights: [Double]
    let gaps: [Double]
    let inset: CGFloat
    let tallest: CGFloat
    let color: Color

    @Environment(AppModel.self) private var model

    static let dot: CGFloat = 2

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.heights == rhs.heights && lhs.gaps == rhs.gaps && lhs.inset == rhs.inset && lhs.tallest == rhs.tallest && lhs.color == rhs.color
    }

    static func barHeight(_ share: Double, tallest: CGFloat) -> CGFloat {
        share <= 0 ? dot : max(dot + 1, dot + CGFloat(share) * (tallest - dot))
    }

    var body: some View {
        let _ = BodyProbe.hit("LoudnessBars", model)
        Canvas { [heights, gaps, inset, tallest, color] context, size in
            let count = heights.count
            guard count > 0 else { return }
            let middle = size.height / 2
            let width = ScrubberTrack.Style.barWidth
            let cuts = gaps.map { size.width * $0 }
            for (index, share) in heights.enumerated() {
                let x = ScrubberTrack.knobCentre(ratio: (Double(index) + 0.5) / Double(count), width: size.width, inset: inset)
                if cuts.contains(where: { abs($0 - x) < width }) { continue }
                let height = Self.barHeight(share, tallest: tallest)
                context.fill(
                    Path(roundedRect: CGRect(x: x - width / 2, y: middle - height / 2, width: width, height: height), cornerRadius: width / 2),
                    with: .color(color)
                )
            }
        }
    }
}

/// A short upright tick at each flag; equatable so the playhead's moves don't redraw it.
struct FlagTicks: View, Equatable {
    let ratios: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            for ratio in ratios {
                let x = (size.width * ratio).rounded()
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: size.height), cornerRadius: 1), with: .color(color))
            }
        }
    }
}

/// While Find has matches, a tick for each under the track, clear of its hit area; a click on a tick goes to that match.
struct FindScrubberStrip: View {
    let find: TranscriptFinder
    let duration: Double
    let inset: CGFloat
    /// The scrubber's height, which the strip sits just under.
    var top = ScrubberTrack.Style.band.hitHeight

    static let height: CGFloat = 8

    var body: some View {
        let ratios = find.isOpen ? FindScrubberTicks.ratios(times: find.matchTimes, duration: duration) : []
        if ratios.contains(where: { $0 != nil }) {
            let current = find.currentMatchIndex
            GeometryReader { geo in
                FindScrubberTicks(ratios: ratios, current: current, inset: inset)
                    .equatable()
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        if let index = FindScrubberTicks.index(atX: point.x, ratios: ratios, width: geo.size.width, inset: inset) {
                            find.select(matchAt: index)
                        }
                    }
            }
            .frame(height: Self.height)
            .offset(y: top)
            .accessibilityHidden(true)
        }
    }
}

/// One tick per match on the knob's travel, the current one taller and drawn last; equatable so the playhead's moves don't redraw it.
struct FindScrubberTicks: View, Equatable {
    let ratios: [Double?]
    let current: Int
    let inset: CGFloat

    var body: some View {
        Canvas { context, size in
            var drawn = Set<Int>()
            for (index, ratio) in ratios.enumerated() where index != current {
                guard let ratio else { continue }
                let x = ScrubberTrack.knobCentre(ratio: ratio, width: size.width, inset: inset).rounded()
                guard drawn.insert(Int(x)).inserted else { continue }
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: 4), cornerRadius: 1), with: .color(FindMarkTrack.tick))
            }
            if ratios.indices.contains(current), let ratio = ratios[current] {
                let x = ScrubberTrack.knobCentre(ratio: ratio, width: size.width, inset: inset).rounded()
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: 0, width: 3, height: 7), cornerRadius: 1.5), with: .color(DS.Color.findCurrent))
            }
        }
    }

    /// Each time as a share of the duration, clamped to the track; nothing when the duration is unknown.
    static func ratios(times: [Double?], duration: Double) -> [Double?] {
        guard duration > 0 else { return [] }
        return times.map { $0.map { min(max($0 / duration, 0), 1) } }
    }

    static func index(atX x: CGFloat, ratios: [Double?], width: CGFloat, inset: CGFloat) -> Int? {
        FindTickHit.nearest(
            to: x,
            positions: ratios.map { $0.map { ScrubberTrack.knobCentre(ratio: $0, width: width, inset: inset) } },
            slop: FindMarkTrack.hitSlop
        )
    }
}

/// Puts its one child with its bottom-left corner `left` points along the track's top edge, `top` points lower, and a few points above it.
private struct BubblePlacement: Layout {
    let left: CGFloat
    var top: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(.unspecified)
        child.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY + top - 4), anchor: .bottomLeading, proposal: ProposedViewSize(size))
    }
}
