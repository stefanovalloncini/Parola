import SwiftUI

struct PlayerBar: View {
    @Environment(PlaybackController.self) private var playback
    @State private var scrubValue: Double = 0
    @State private var isScrubbing = false

    private var shownTime: Double { isScrubbing ? scrubValue : playback.currentTime }
    private var isLoading: Bool { playback.duration <= 0 }

    var body: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { shownTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(playback.duration, 0.01),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = playback.currentTime
                        isScrubbing = true
                    } else {
                        playback.seek(to: scrubValue)
                        isScrubbing = false
                    }
                }
            )
            .tint(DS.Color.accentFill)
            .frame(height: 28)
            .accessibilityLabel(Text("Playback position"))
            .accessibilityValue(Text("\(ClockTime.string(shownTime)) of \(ClockTime.string(playback.duration))"))

            ZStack {
                HStack {
                    Text(ClockTime.string(shownTime))
                    Spacer()
                    Text(ClockTime.remaining(duration: playback.duration, elapsed: shownTime))
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

                HStack(spacing: 28) {
                    skipButton(seconds: -5, symbol: "gobackward.5", label: "Back 5 seconds")
                    playButton
                    skipButton(seconds: 5, symbol: "goforward.5", label: "Forward 5 seconds")
                }
            }
        }
        .padding(.horizontal, DS.Layout.screenMargin)
        .padding(.top, DS.Spacing.small)
        .padding(.bottom, DS.Spacing.snug)
        .disabled(isLoading)
        .opacity(isLoading ? DS.Opacity.disabled : 1)
    }

    private func skipButton(seconds: Double, symbol: String, label: LocalizedStringKey) -> some View {
        Button { playback.skip(by: seconds) } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(label))
    }

    private var playButton: some View {
        Button { playback.toggle() } label: {
            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(DS.Color.onAccent)
                .offset(x: playback.isPlaying ? 0 : 1.5)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 52, height: 52)
                .background(Circle().fill(DS.Color.accentFill))
        }
        .accessibilityLabel(playback.isPlaying ? Text("Pause") : Text("Play"))
    }
}
