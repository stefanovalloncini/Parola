import SwiftUI
import ParolaCore

struct PlayerBar: View {
    var audioURL: URL?
    var favoriteTimes: [Double] = []
    var speakerSpans: [SpeakerSpan] = []
    var speakerSlots: [String: Int] = [:]
    @Environment(PlaybackController.self) private var playback
    @State private var scrubValue: Double = 0
    @State private var isScrubbing = false
    @State private var peaks: LoudnessPeaks?

    private var shownTime: Double { isScrubbing ? scrubValue : playback.currentTime }
    private var isLoading: Bool { playback.duration <= 0 }

    var body: some View {
        VStack(spacing: 2) {
            LoudnessScrubber(
                peaks: peaks,
                duration: playback.duration,
                time: shownTime,
                favoriteTimes: favoriteTimes,
                onScrub: { time in
                    if !isScrubbing {
                        isScrubbing = true
                    }
                    scrubValue = time
                },
                onCommit: { time in
                    playback.seek(to: time)
                    isScrubbing = false
                }
            )
            .frame(height: 28)
            .overlay(alignment: .bottom) {
                if !speakerSpans.isEmpty, playback.duration > 0 {
                    SpeakerBandStrip(spans: speakerSpans, duration: playback.duration, slots: speakerSlots)
                        .equatable()
                        .frame(height: 3)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Playback position"))
            .accessibilityValue(Text("\(ClockTime.string(shownTime)) of \(ClockTime.string(playback.duration))"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.skip(by: 5)
                case .decrement: playback.skip(by: -5)
                @unknown default: break
                }
            }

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
        // Any larger and the times run into the buttons.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, DS.Layout.screenMargin)
        .padding(.top, DS.Spacing.small)
        .padding(.bottom, DS.Spacing.snug)
        .disabled(isLoading)
        .opacity(isLoading ? DS.Opacity.disabled : 1)
        .task(id: audioURL) {
            peaks = nil
            peaks = await PlayerLoudness.peaks(for: audioURL)
        }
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

enum PlayerLoudness {
    /// Only an entry's own media keeps its peaks, in the `.parola` bundle beside it; the measuring runs off the main actor once per file.
    static func peaks(for media: URL?) async -> LoudnessPeaks? {
        guard let media, let bundle = bundle(of: media) else { return nil }
        return await LoudnessSidecar.loadOrMeasure(bundle: bundle, media: media)?.peaks
    }

    static func bundle(of media: URL) -> URL? {
        let folder = media.deletingLastPathComponent()
        return folder.pathExtension == "parola" ? folder : nil
    }
}

private struct LoudnessScrubber: View {
    let peaks: LoudnessPeaks?
    let duration: Double
    let time: Double
    let favoriteTimes: [Double]
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var heights: [Double] = []
    @State private var width: CGFloat = 0

    private static let barWidth: CGFloat = 2
    private static let barGap: CGFloat = 1.5
    private static let tallest: CGFloat = 18
    private static let dot: CGFloat = 2
    private static let tick: CGFloat = 4

    private var ratio: Double { duration > 0 ? min(1, max(0, time / duration)) : 0 }

    var body: some View {
        Canvas { [heights, ratio, favoriteRatios, grey] context, size in
            let middle = size.height / 2
            let count = heights.count
            guard count > 0 else { return }
            let step = size.width / CGFloat(count)
            let playedX = size.width * ratio
            for (index, share) in heights.enumerated() {
                let x = step * (CGFloat(index) + 0.5)
                let height = share <= 0 ? Self.dot : max(Self.dot + 1, Self.dot + CGFloat(share) * (Self.tallest - Self.dot))
                let rect = CGRect(x: x - Self.barWidth / 2, y: middle - height / 2, width: Self.barWidth, height: height)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: Self.barWidth / 2),
                    with: .color(x <= playedX ? DS.Color.accentFill : grey)
                )
            }
            for favorite in favoriteRatios {
                let x = (size.width * favorite).rounded()
                let rect = CGRect(x: x - 1, y: middle - Self.tallest / 2 - Self.tick - 1, width: 2, height: Self.tick)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.orange))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { onScrub(time(atX: $0.location.x)) }
                .onEnded { onCommit(time(atX: $0.location.x)) }
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: Layout(width: width, duration: duration, peaks: peaks)) {
            heights = Self.heights(peaks: peaks, duration: duration, width: width)
        }
    }

    private struct Layout: Equatable {
        let width: CGFloat
        let duration: Double
        let peaks: LoudnessPeaks?
    }

    private var grey: Color {
        Color.primary.opacity(contrast == .increased ? 0.35 : 0.2)
    }

    private var favoriteRatios: [Double] {
        guard duration > 0 else { return [] }
        return favoriteTimes.map { min(1, max(0, $0 / duration)) }
    }

    private func time(atX x: CGFloat) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return Double(min(1, max(0, x / width))) * duration
    }

    static func heights(peaks: LoudnessPeaks?, duration: Double, width: CGFloat) -> [Double] {
        let count = max(0, Int((width + barGap) / (barWidth + barGap)))
        guard let peaks, duration > 0 else { return Array(repeating: 0, count: count) }
        return peaks.barHeights(count: count, duration: duration)
    }
}
