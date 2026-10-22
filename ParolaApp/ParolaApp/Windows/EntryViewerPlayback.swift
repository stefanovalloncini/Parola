import SwiftUI
import ParolaCore

/// The window's own transport. It drives the session's player, never the main window's.
struct EntryViewerPlaybackBar: View {
    let session: EntryWindowSession

    @State private var scrubbingTo: Double?

    var body: some View {
        VStack(spacing: DS.Spacing.small) {
            ScrubberTrack(
                progress: scrubbingTo ?? session.playback.currentTime,
                duration: session.durationSeconds,
                onScrub: { scrubbingTo = $0 },
                onCommit: { target in
                    session.playback.seek(to: target, precise: false)
                    scrubbingTo = nil
                }
            )
            .frame(height: 18)
            .axLeaf("Slider.Scrub")

            HStack(spacing: DS.Spacing.regular) {
                PlaybackSkipButton(skip: .back) { session.playback.skip(by: PlaybackSkip.back.seconds) }
                    .axLeaf("Button.SkipBack")

                Button { session.playback.togglePlayPause() } label: {
                    Image(systemName: session.playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(DS.Font.bodyStrong)
                        .foregroundStyle(DS.Color.onAccent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(DS.Color.accentFill))
                }
                .buttonStyle(.plain)
                .help(session.playback.isPlaying ? "Pause" : "Play")
                .accessibilityLabel(session.playback.isPlaying ? "Pause" : "Play")
                .axLeaf("Button.Play")

                PlaybackSkipButton(skip: .forward) { session.playback.skip(by: PlaybackSkip.forward.seconds) }
                    .axLeaf("Button.SkipForward")

                Spacer(minLength: DS.Spacing.small)

                Text(verbatim: PlaybackProgressView.timeLabel(
                    current: scrubbingTo ?? session.playback.currentTime,
                    total: session.durationSeconds
                ))
                .font(DS.Font.mono)
                .foregroundStyle(DS.Color.secondaryText)
                .axLeaf("Label.Time")

                Picker("Playback speed", selection: Binding(get: { session.playback.rate }, set: { session.playback.setRate($0) })) {
                    ForEach(PlaybackSpeed.all, id: \.self) { speed in
                        Text(verbatim: PlaybackSpeed.label(speed)).tag(speed)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Playback speed")
                .axLeaf("Picker.Rate")
            }
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
        .chromeSurface()
    }
}
