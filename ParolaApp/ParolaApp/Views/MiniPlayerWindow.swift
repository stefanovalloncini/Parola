import SwiftUI
import AVKit
import ParolaCore

/// A small glass player: the open transcript's title, the segment being said, a scrubber and the media band's transport.
struct MiniPlayerWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubbingTo: Double?
    @State private var hovering = false

    static let width: CGFloat = 360
    static let radius: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(spacing: DS.Spacing.small) {
            titleRow
            currentSegment
            PlaybackProgressView(playback: model.playback, scrubbingTo: $scrubbingTo, style: .compact, speakerPaint: SpeakerBandPaint(colorIndices: model.peopleController.speakerColorIndices))
            controls
        }
        .id(model.themeRevision)
        .padding(14)
        .frame(width: Self.width)
        .glassEffect(.regular, in: shape)
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(DS.Color.separator, lineWidth: 1)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : DS.Motion.rowState, value: hovering)
        .axBranch("MiniPlayer")
    }

    private var transcript: Transcript? { model.transcript }

    private var titleRow: some View {
        HStack(spacing: DS.Spacing.small) {
            Text(verbatim: transcript == nil ? "" : TranscriptTitleBlock.parts(of: model.transcriptHeaderTitle).name)
                .font(DS.Font.caption)
                .foregroundStyle(DS.Color.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { dismissWindow(id: "mini-player") } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(GlyphButtonStyle(side: 20, form: .circle))
            .keyboardShortcut("w", modifiers: .command)
            .opacity(hovering || model.voiceOverIsRunning ? 1 : 0)
            .help("Close")
            .accessibilityLabel("Close")
            .axLeaf("MiniPlayer.Button.Close")
        }
        .frame(height: 20)
    }

    @ViewBuilder
    private var currentSegment: some View {
        Group {
            if let transcript {
                let segment = model.currentSegmentID.flatMap {
                    Self.segment(withID: $0, in: transcript.segments, hint: model.currentSegmentIndex)
                }
                if let segment {
                    segmentText(segment, primary: true)
                        .id(segment.id)
                        .transition(.opacity)
                } else if let first = transcript.segments.first {
                    segmentText(first, primary: false)
                }
            } else {
                Text("Open a transcript to play it here")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minHeight: 52, alignment: .topLeading)
        .animation(reduceMotion ? nil : DS.Motion.route, value: model.currentSegmentID)
    }

    private func segmentText(_ segment: TranscriptSegment, primary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if primary, let speaker = segment.speaker, let name = SegmentCard.speakerLabel(for: speaker) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.peopleController.speakerColor(for: speaker))
                    .lineLimit(1)
            }
            Text(verbatim: segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(DS.Font.body)
                .foregroundStyle(primary ? DS.Color.primaryText : DS.Color.secondaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func segment(withID id: TranscriptSegment.ID, in segments: [TranscriptSegment], hint: Int?) -> TranscriptSegment? {
        if let hint, segments.indices.contains(hint), segments[hint].id == id {
            return segments[hint]
        }
        return segments.first(where: { $0.id == id })
    }

    private var controls: some View {
        HStack(spacing: DS.Spacing.small) {
            Button { model.stepSegment(forward: false) } label: {
                Image(systemName: SegmentStep.previous.symbol)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
            }
            .buttonStyle(GlyphButtonStyle(side: 28, form: .circle))
            .disabled(transcript == nil)
            .help("Previous segment")
            .accessibilityLabel("Previous segment")
            .axLeaf("MiniPlayer.Button.Previous")

            PlayPauseButton(isPlaying: model.isPlaying, side: 32, glyph: DS.Font.bodyStrong) { model.togglePlayPause() }
                .disabled(model.player == nil)
                .axLeaf("MiniPlayer.Button.PlayPause")

            Button { model.stepSegment(forward: true) } label: {
                Image(systemName: SegmentStep.next.symbol)
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.primaryText)
            }
            .buttonStyle(GlyphButtonStyle(side: 28, form: .circle))
            .disabled(transcript == nil)
            .help("Next segment")
            .accessibilityLabel("Next segment")
            .axLeaf("MiniPlayer.Button.Next")
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            PlaybackTimeLabel(playback: model.playback, scrubbingTo: scrubbingTo)
        }
    }
}
