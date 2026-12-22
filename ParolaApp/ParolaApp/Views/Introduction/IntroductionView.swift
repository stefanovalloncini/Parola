import SwiftUI

/// The whole window during the first run: one moment over the stage, with one button under it.
struct IntroductionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DemoPlayback.self) private var playback: DemoPlayback?
    @State private var appeared = Date.now
    @State private var begun: Date?

    /// The mark only breathes, which a third of the frames of a fast display show as well.
    private static let restInterval = 1.0 / 30.0

    var body: some View {
        ZStack(alignment: .bottom) {
            IntroductionStage()
            GeometryReader { proxy in
                if let playback {
                    TimelineView(.animation(minimumInterval: begun == nil ? Self.restInterval : nil, paused: isAtRest(playback))) { context in
                        scene(playback, at: context.date, size: proxy.size)
                    }
                }
            }
            .ignoresSafeArea()
            button
                .padding(.bottom, DS.Intro.buttonInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.introduction.step, initial: true) { _, step in
            begun = step == .hello ? nil : begun ?? .now
            if step == .hello { appeared = .now }
        }
        .task(id: begun) {
            guard begun != nil, let playback, playback.autoplays else { return }
            try? await Task.sleep(for: .seconds(IntroductionFilm.voiceDelay))
            guard !Task.isCancelled else { return }
            playback.start()
        }
        .onDisappear { playback?.stop() }
        .axBranch("Introduction")
    }

    private func isAtRest(_ playback: DemoPlayback) -> Bool {
        guard let begun else { return reduceMotion && Date.now.timeIntervalSince(appeared) > 1 }
        return playback.isSettled && Date.now.timeIntervalSince(begun) > IntroductionFilm.voiceDelay + 1
    }

    private func scene(_ playback: DemoPlayback, at date: Date, size: CGSize) -> some View {
        let script = playback.script
        let film = IntroductionFilm(
            risen: date.timeIntervalSince(appeared),
            begun: begun.map { date.timeIntervalSince($0) },
            voice: playback.voice,
            size: size,
            levels: script.bars(IntroductionFilm.barCount(stage: size)),
            voiceLength: script.duration,
            reduceMotion: reduceMotion
        )
        return IntroductionScene(film: film, words: script.spokenWords, spoken: script.words.map { $0.start...$0.end }) {
            IntroductionVoiceControls(playback: playback, second: Int(film.voice ?? 0))
        }
    }

    private var button: some View {
        let introduction = model.introduction, begins = introduction.step == .hello
        return Button {
            if begins { introduction.advance() } else { introduction.finish() }
        } label: {
            Text(begins ? "Begin" : "Get Started")
                .frame(minWidth: DS.Intro.buttonMinWidth)
                .contentTransition(.opacity)
        }
        .buttonStyle(DSPillButtonStyle(kind: .primary, size: .regular))
        .keyboardShortcut(.defaultAction)
        .animation(DS.Motion.crossfade, value: begins)
        .axLeaf(begins ? "Introduction.Button.Begin" : "Introduction.Button.Finish")
    }
}

/// Under the timeline: whose voice it is, how far along, and a way to silence it or hear it again.
private struct IntroductionVoiceControls: View {
    let playback: DemoPlayback
    /// Handed in: the player's clock moves without telling a view.
    let second: Int

    var body: some View {
        HStack(spacing: DS.Spacing.medium) {
            if let credit = playback.script.voiceCredit {
                Text("Computer-generated voice")
                    .help(credit)
                    .axLeaf("Introduction.Text.VoiceCredit")
            }
            Spacer()
            if let player = playback.player {
                Text(verbatim: AppFormat.elapsed(TimeInterval(second)))
                    .monospacedDigit()
                if playback.isSettled {
                    icon("arrow.counterclockwise", "Replay") { player.replay() }
                        .axLeaf("Introduction.Button.Replay")
                }
                icon(player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", player.isMuted ? "Unmute" : "Mute") {
                    player.isMuted.toggle()
                }
                .axLeaf("Introduction.Button.Mute")
            }
        }
        .font(DS.Font.caption)
        .foregroundStyle(DS.Color.secondaryText)
    }

    private func icon(_ symbol: String, _ name: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(DS.Font.secondary)
                .frame(width: DS.Intro.controlSide, height: DS.Intro.controlSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(reach: .zero))
        .help(name)
        .accessibilityLabel(name)
    }
}

extension View {
    /// Holds the demo clip above `ContentView`'s theme identity, so changing the accent mid-introduction doesn't rebuild the player and replay the audio.
    func demoPlayback() -> some View {
        modifier(DemoPlaybackOwner())
    }
}

private struct DemoPlaybackOwner: ViewModifier {
    @Environment(AppModel.self) private var model
    // Built when the introduction opens rather than up front: a player at launch would decode the clip for everyone.
    @State private var playback: DemoPlayback?

    func body(content: Content) -> some View {
        content
            .environment(playback)
            .task(id: model.introduction.isPresented) {
                guard model.introduction.isPresented else { return }
                playback = DemoPlayback(silent: model.mode == .test)
            }
    }
}
