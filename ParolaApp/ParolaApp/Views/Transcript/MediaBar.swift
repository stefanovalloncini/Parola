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
        .buttonStyle(.plain)
        .help(isPlaying ? "Pause" : "Play")
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// The player under the text: one opaque band whose controls sit on the reading column's edges.
struct MediaBar: View {
    let playback: TranscriptPlayback
    var chapters: [Chapter] = []
    var hasTranslation = false
    var quietsPlay = false

    @Environment(AppModel.self) private var model
    @State private var scrubbingTo: Double?
    @State private var columnWidth: CGFloat = .infinity
    @AppStorage("mediaBarShowsRemaining", store: DefaultsStore.current) private var showsRemaining = false

    static let height = DS.Layout.mediaBand
    static let hidesTimesBelow: CGFloat = 460
    static let hidesSkipsBelow: CGFloat = 380

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                transport
                if columnWidth >= Self.hidesTimesBelow {
                    ElapsedTimeLabel(playback: playback, scrubbingTo: scrubbingTo)
                        .padding(.leading, DS.Spacing.regular)
                        .padding(.trailing, DS.Spacing.small)
                }
                PlaybackProgressView(playback: playback, scrubbingTo: $scrubbingTo, chapters: chapters)
                    .padding(.leading, columnWidth >= Self.hidesTimesBelow ? 0 : DS.Spacing.regular)
                    .padding(.trailing, columnWidth >= Self.hidesTimesBelow ? 0 : DS.Spacing.regular)
                if columnWidth >= Self.hidesTimesBelow {
                    DurationTimeLabel(playback: playback, showsRemaining: $showsRemaining)
                        .padding(.leading, DS.Spacing.small)
                        .padding(.trailing, DS.Spacing.regular)
                }
                options
            }
            .frame(height: 36)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
        .onReadingColumn(hasTranslation: hasTranslation)
        .frame(height: Self.height)
        .background(DS.Palette.band)
        .overlay(alignment: .top) { BandHairline() }
        .toastAnchor(above: true)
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
            skipSilencesButton
            speedMenu
        }
        .padding(.horizontal, 4)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private var skipSilencesButton: some View {
        let isOn = model.skipSilences
        return Button { model.skipSilences.toggle() } label: {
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
        let rate = playback.rate
        return Menu {
            ForEach(PlaybackSpeed.all, id: \.self) { s in
                Button {
                    playback.setRate(s)
                } label: {
                    if abs(s - rate) < 0.001 {
                        Label(PlaybackSpeed.label(s), systemImage: "checkmark")
                    } else {
                        Text(PlaybackSpeed.label(s))
                    }
                }
            }
            Divider()
            Toggle("Skip Silences", isOn: Binding(get: { model.skipSilences }, set: { model.skipSilences = $0 }))
            if model.hasVideo {
                Button(model.hidesVideo ? "Show Video" : "Hide Video") { model.hidesVideo.toggle() }
            }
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
    var style: ScrubberTrack.Style = .band

    var body: some View {
        ScrubberTrack(
            progress: scrubbingTo ?? playback.currentTime,
            duration: playback.durationSeconds,
            chapters: chapters,
            style: style,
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

/// The playhead's time, left of the track.
private struct ElapsedTimeLabel: View {
    let playback: TranscriptPlayback
    let scrubbingTo: Double?

    var body: some View {
        Text(verbatim: PlaybackProgressView.format(scrubbingTo ?? playback.currentTime))
            .font(DS.Font.secondaryDigits)
            .foregroundStyle(DS.Color.secondaryText)
            .frame(minWidth: 40, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// The duration, or the time left when clicked; a landing take's clock shrinks into it.
private struct DurationTimeLabel: View {
    let playback: TranscriptPlayback
    @Binding var showsRemaining: Bool

    var body: some View {
        let total = playback.durationSeconds
        let text = showsRemaining
            ? "\u{2212}" + PlaybackProgressView.format(max(0, total - playback.currentTime))
            : PlaybackProgressView.format(total)
        Text(verbatim: text)
            .font(DS.Font.secondaryDigits)
            .foregroundStyle(DS.Color.secondaryText)
            .frame(minWidth: 40, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { showsRemaining.toggle() }
            .stageLandingDestination(.time)
            .help(showsRemaining ? "Show the full length" : "Show the time left")
            .accessibilityHidden(true)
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

        var hitHeight: CGFloat { self == .band ? 20 : 12 }
        var track: CGFloat { self == .band ? 4 : 3 }
        var trackLifted: CGFloat { self == .band ? 6 : 3 }
        var knob: CGFloat { self == .band ? 14 : 10 }
        var knobLifted: CGFloat { self == .band ? 16 : 10 }
        var knobDragged: CGFloat { self == .band ? 18 : 10 }
        /// The knob's centre stops this far from each end, so its biggest size stays inside the track.
        var travelInset: CGFloat { knobDragged / 2 }
    }

    let progress: Double
    let duration: Double
    var chapters: [Chapter] = []
    var style: Style = .band
    /// How the playhead moves to a new `progress`; set while playing, so the 0.2 s ticks read as one steady slide.
    var glide: Animation?
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging: Bool = false
    @State private var hoverX: CGFloat?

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

    static func chapterTitle(at time: Double, in chapters: [Chapter]) -> String? {
        chapters.filter { $0.start <= time }.max { $0.start < $1.start }?.title
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let inset = style.travelInset
            let ratio = duration > 0 ? min(1, max(0, progress / duration)) : 0
            let knobX = Self.knobCentre(ratio: ratio, width: width, inset: inset)
            let isHovering = hoverX != nil
            let lifted = isDragging || isHovering
            let trackHeight = lifted ? style.trackLifted : style.track
            let knobSide = isDragging ? style.knobDragged : (isHovering ? style.knobLifted : style.knob)
            let showsKnob = duration > 0 && (style == .band || lifted)

            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(contrast == .increased ? 0.30 : 0.14))
                    Capsule().fill(DS.Color.accentFill).frame(width: ratio > 0 ? knobX : 0)
                }
                .frame(height: trackHeight)
                .mask { ChapterGapMask(ratios: gapFractions(width: width, inset: inset)).equatable() }

                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : Color.black.opacity(0.12), lineWidth: contrast == .increased ? 1 : 0.5))
                    .frame(width: knobSide, height: knobSide)
                    .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .offset(x: knobX - knobSide / 2)
                    .opacity(showsKnob ? 1 : 0)
            }
            .animation(reduceMotion ? nil : glide, value: progress)
            .frame(width: width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0, width > 0 else { return }
                        isDragging = true
                        onScrub(Self.ratio(atX: value.location.x, width: width, inset: inset) * duration)
                    }
                    .onEnded { value in
                        guard duration > 0, width > 0 else { return }
                        onCommit(Self.ratio(atX: value.location.x, width: width, inset: inset) * duration)
                        isDragging = false
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: hoverX = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let x = hoverX, style == .band, duration > 0, width > 0 {
                    ScrubberBubble(text: bubbleText(at: x, width: width, inset: inset))
                        .alignmentGuide(.leading) { d in -min(max(x - d.width / 2, 0), max(0, width - d.width)) }
                        .alignmentGuide(.top) { d in d.height - 2 }
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: lifted)
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: isDragging)
        }
        .frame(height: style.hitHeight)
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
    }

    private func gapFractions(width: CGFloat, inset: CGFloat) -> [Double] {
        guard style == .band, duration > 0, width > 0 else { return [] }
        return chapters.map { $0.start / duration }.filter { $0 > 0.002 && $0 < 0.998 }.sorted()
            .map { Double(Self.knobCentre(ratio: $0, width: width, inset: inset) / width) }
    }

    private func bubbleText(at x: CGFloat, width: CGFloat, inset: CGFloat) -> String {
        let time = Self.ratio(atX: x, width: width, inset: inset) * duration
        let stamp = PlaybackProgressView.format(time)
        guard let title = Self.chapterTitle(at: time, in: chapters) else { return stamp }
        return stamp + " \u{00B7} " + title
    }

    private func step(by delta: Double) -> KeyPress.Result {
        guard duration > 0 else { return .ignored }
        onCommit(Self.stepped(progress, by: delta, duration: duration))
        return .handled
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

private struct ScrubberBubble: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, DS.Spacing.small)
            .frame(height: 22)
            .frame(maxWidth: 240)
            .glassEffect(.regular, in: Capsule())
    }
}
