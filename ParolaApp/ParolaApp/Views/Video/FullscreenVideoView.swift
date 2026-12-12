import AppKit
import SwiftUI
import ParolaCore

struct FullscreenVideoView: View {
    let video: FullscreenVideo

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(VideoCaptionsSetting.key, store: DefaultsStore.current) private var captionsShown = true

    static let controlsHeight: CGFloat = 52
    static let controlsMargin: CGFloat = 32

    var body: some View {
        let playback = model.playback
        let lost = model.player == nil || !model.hasVideo
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.black
                if let player = playback.player {
                    PlayerSurface(player: player) { model.exitFullscreenVideo() }
                }
                if captionsShown {
                    VideoCaptionLayer(
                        playback: playback,
                        translation: { model.transcript?.translation?.segments },
                        videoWidth: geo.size.width
                    )
                    .frame(maxWidth: geo.size.width * 0.86)
                    .padding(.bottom, Self.controlsHeight + 2 * Self.controlsMargin)
                }
                VideoBadgeView(badge: video.badge)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, Self.controlsMargin)
                FullscreenControls(video: video, playback: playback, captionsShown: $captionsShown)
                    .frame(maxWidth: 980)
                    .padding(.horizontal, 40)
                    .padding(.bottom, Self.controlsMargin)
                    .opacity(video.chrome.controlsShown ? 1 : 0)
                    .allowsHitTesting(video.chrome.controlsShown)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: video.chrome.controlsShown)
            }
        }
        .ignoresSafeArea()
        .onContinuousHover { _ in video.chrome.noteActivity() }
        .environment(\.colorScheme, .dark)
        .onAppear {
            video.chrome.isPlaying = { playback.isPlaying }
            video.chrome.noteActivity()
        }
        .onChange(of: playback.isPlaying) { _, _ in video.chrome.noteActivity() }
        .onChange(of: lost) { _, lost in
            if lost { model.exitFullscreenVideo() }
        }
        .axBranch("FullscreenVideo")
    }
}

/// Play, the scrubber with its flags and chapters, the times, Flag, captions, speed and the way out, in one glass bar.
private struct FullscreenControls: View {
    let video: FullscreenVideo
    let playback: TranscriptPlayback
    @Binding var captionsShown: Bool

    @Environment(AppModel.self) private var model
    @State private var scrubbingTo: Double?
    @State private var preview = FramePreviewer()

    var body: some View {
        let live = video.chrome.controlsShown
        HStack(spacing: DS.Spacing.regular) {
            PlayPauseButton(isPlaying: playback.isPlaying, side: 36, glyph: .system(size: 14, weight: .semibold)) {
                playback.togglePlayPause()
            }
            .axLeaf("FullscreenVideo.Button.PlayPause")
            FullscreenTimeline(
                playback: playback, live: live, scrubbingTo: $scrubbingTo, preview: preview,
                speakerPaint: SpeakerBandPaint(colorIndices: model.peopleController.speakerColorIndices)
            )
            HStack(spacing: 2) {
                if model.canAddFlags {
                    glyph("flag", label: "Add Flag", help: "Add Flag (M)") { model.addFlagAtPlayhead() }
                        .axLeaf("FullscreenVideo.Button.Flag")
                }
                glyph(captionsShown ? "captions.bubble.fill" : "captions.bubble",
                      label: captionsShown ? "Hide Captions" : "Show Captions",
                      help: captionsShown ? "Hide Captions (C)" : "Show Captions (C)") {
                    captionsShown.toggle()
                }
                .contextMenu { VideoCaptionOptions() }
                .axLeaf("FullscreenVideo.Button.Captions")
                PlaybackSpeedMenu(playback: playback)
                glyph("arrow.down.right.and.arrow.up.left", label: "Exit Full Screen", help: "Exit Full Screen (Esc)") {
                    model.exitFullscreenVideo()
                }
                .axLeaf("FullscreenVideo.Button.Exit")
            }
        }
        .padding(.horizontal, DS.Spacing.regular)
        .frame(height: FullscreenVideoView.controlsHeight)
        .glassEffect(.regular, in: Capsule())
        .onHover { inside in
            video.chrome.pointerOnControls = inside
            video.chrome.noteActivity()
        }
        .task(id: FramePreviewSource(url: playback.installedURL, install: playback.installs)) { preview.attach(url: playback.installedURL) }
    }

    private func glyph(_ symbol: String, label: LocalizedStringKey, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(DS.Color.primaryText)
        }
        .buttonStyle(GlyphButtonStyle(width: 32, height: 32, form: .circle))
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The times and the scrubber: the one part that follows the clock, and only while the controls show.
private struct FullscreenTimeline: View {
    let playback: TranscriptPlayback
    let live: Bool
    @Binding var scrubbingTo: Double?
    let preview: FramePreviewer
    let speakerPaint: SpeakerBandPaint

    @Environment(AppModel.self) private var model
    @State private var parked: Double = 0

    var body: some View {
        let progress = live ? (scrubbingTo ?? playback.currentTime) : parked
        let duration = playback.durationSeconds
        HStack(spacing: DS.Spacing.regular) {
            time(progress, total: duration)
            ScrubberTrack(
                progress: progress,
                duration: duration,
                chapters: model.smartChapters,
                flags: model.selectedEntryFlags,
                segments: playback.segments,
                preview: preview,
                speakers: playback.speakerSpans,
                speakerPaint: speakerPaint,
                glide: live && playback.isPlaying && scrubbingTo == nil ? .linear(duration: 0.2 / max(playback.rate, 0.25)) : nil,
                onScrub: { target in
                    scrubbingTo = target
                    playback.scrub(to: target)
                },
                onCommit: { target in
                    playback.finishScrub(at: target)
                    scrubbingTo = nil
                }
            )
            .axLeaf("FullscreenVideo.Scrubber")
            time(duration, total: duration)
        }
        .onChange(of: live) { _, isLive in
            if !isLive { parked = playback.currentTime }
        }
    }

    private func time(_ seconds: Double, total: Double) -> some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: String(PlaybackProgressView.format(total).map { $0.isNumber ? "8" : $0 })).hidden()
            Text(verbatim: PlaybackProgressView.format(seconds))
        }
        .font(DS.Font.secondaryDigits)
        .foregroundStyle(DS.Color.primaryText)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

enum FullscreenVideoKey: Equatable {
    case togglePlayPause
    case skipBack
    case skipForward
    case previousFlag
    case nextFlag
    case addFlag
    case copyTime
    case toggleCaptions
    case faster
    case slower
    case exit
    case swallowRepeat
}

enum FullscreenVideoKeys {
    nonisolated static func action(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?,
        isRepeat: Bool = false,
        canFlag: Bool
    ) -> FullscreenVideoKey? {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        switch (keyCode, relevant) {
        case (53, []): return .exit
        case (3, [.command, .control]): return .exit
        case (8, [.command, .control]): return .copyTime
        case (49, []): return isRepeat ? .swallowRepeat : .togglePlayPause
        case (123, []), (123, [.command]): return .skipBack
        case (124, []), (124, [.command]): return .skipForward
        case (123, [.command, .option]): return .previousFlag
        case (124, [.command, .option]): return .nextFlag
        default: break
        }
        guard relevant.subtracting(.shift).isEmpty else { return nil }
        switch characters?.lowercased() {
        case "m" where relevant.isEmpty: return canFlag ? (isRepeat ? .swallowRepeat : .addFlag) : nil
        case "c" where relevant.isEmpty: return .toggleCaptions
        case ">": return .faster
        case "<": return .slower
        default: return nil
        }
    }

    /// The full-screen window's own keys; true when one was used here.
    @MainActor
    static func handle(_ event: NSEvent, model: AppModel) -> Bool {
        guard let key = action(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            characters: event.characters,
            isRepeat: event.isARepeat,
            canFlag: model.canAddFlags
        ) else { return false }
        let playback = model.playback
        switch key {
        case .togglePlayPause: playback.togglePlayPause()
        case .skipBack: playback.skip(by: PlaybackSkip.back.seconds)
        case .skipForward: playback.skip(by: PlaybackSkip.forward.seconds)
        case .previousFlag: model.jumpToFlag(forward: false)
        case .nextFlag: model.jumpToFlag(forward: true)
        case .addFlag:
            // The badge says it, so the faded controls stay out of the way.
            model.addFlagAtPlayhead()
            return true
        case .copyTime:
            model.copyTime(of: playback)
            return true
        case .toggleCaptions: DefaultsStore.current.set(!captionsShown, forKey: VideoCaptionsSetting.key)
        case .faster: playback.stepRate(faster: true)
        case .slower: playback.stepRate(faster: false)
        case .exit:
            model.exitFullscreenVideo()
            return true
        case .swallowRepeat: return true
        }
        model.fullscreenVideo.chrome.noteActivity()
        return true
    }

    @MainActor
    static var captionsShown: Bool {
        DefaultsStore.current.object(forKey: VideoCaptionsSetting.key) as? Bool ?? true
    }
}
