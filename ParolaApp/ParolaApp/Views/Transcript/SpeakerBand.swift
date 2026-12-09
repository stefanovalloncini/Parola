import SwiftUI
import ParolaCore

/// How the speaker band paints each label: the colour that speaker wears everywhere else, and whether the speaker filter leaves them out.
struct SpeakerBandPaint: Equatable {
    var colorIndices: [String: Int] = [:]
    /// The speakers the filter keeps; nil when no filter is in effect.
    var shown: Set<String>?

    init(colorIndices: [String: Int] = [:], shown: Set<String>? = nil) {
        self.colorIndices = colorIndices
        self.shown = shown
    }

    @MainActor
    init(host: TranscriptHost, displayMode: TranscriptDisplayMode) {
        colorIndices = host.speakerColorIndices
        shown = host.filteredSpeakers(displayMode: displayMode)
    }

    func color(for label: String) -> Color {
        DS.speakerColor(for: label, colorIndex: colorIndices[label])
    }

    func isDimmed(_ label: String) -> Bool {
        shown.map { !$0.contains(label) } ?? false
    }
}

/// Who speaks when, as a thin band under the track on the knob's travel; equatable so the playhead's moves don't redraw it.
struct SpeakerBand: View, Equatable {
    let spans: [SpeakerSpan]
    let duration: Double
    let width: CGFloat
    let inset: CGFloat
    let paint: SpeakerBandPaint
    let increasedContrast: Bool

    @Environment(AppModel.self) private var model

    /// The cut between two speakers' spans that touch.
    static let seam: CGFloat = 1
    /// How far a filtered-out speaker's colour goes toward the band behind it; opaque, so Reduce Transparency changes nothing.
    static let dimming = 0.72

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spans == rhs.spans && lhs.duration == rhs.duration && lhs.width == rhs.width && lhs.inset == rhs.inset
            && lhs.paint == rhs.paint && lhs.increasedContrast == rhs.increasedContrast
    }

    /// Each drawn span's left and right edge along a track `width` wide, a seam short of a next speaker's span it touches
    /// unless that would leave it under two points.
    static func edges(_ drawn: [SpeakerSpan], duration: Double, width: CGFloat, inset: CGFloat) -> [ClosedRange<CGFloat>] {
        let lefts = drawn.map { ScrubberTrack.knobCentre(ratio: $0.start / duration, width: width, inset: inset) }
        return drawn.indices.map { index in
            var right = ScrubberTrack.knobCentre(ratio: drawn[index].end / duration, width: width, inset: inset)
            if index + 1 < drawn.count, lefts[index + 1] - right < seam {
                right = max(min(right, lefts[index + 1] - seam), min(right, lefts[index] + 2))
            }
            return lefts[index]...max(lefts[index] + 1, right)
        }
    }

    var body: some View {
        let _ = BodyProbe.hit("SpeakerBand", model)
        let drawn = SpeakerTimeline.drawn(spans, duration: duration, points: Double(max(0, width - 2 * inset)))
        let edges = Self.edges(drawn, duration: duration, width: width, inset: inset)
        let fills = drawn.map { span in
            let color = paint.color(for: span.speaker)
            return (color: paint.isDimmed(span.speaker) && !increasedContrast ? color.mix(with: DS.Palette.band, by: Self.dimming) : color,
                    outlined: paint.isDimmed(span.speaker) && increasedContrast)
        }
        Canvas { context, size in
            for (edge, fill) in zip(edges, fills) {
                let rect = CGRect(x: edge.lowerBound, y: 0, width: edge.upperBound - edge.lowerBound, height: size.height)
                let path = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
                if fill.outlined {
                    context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: (min(rect.width, rect.height) - 1) / 2), with: .color(fill.color), lineWidth: 1)
                } else {
                    context.fill(path, with: .color(fill.color))
                }
            }
        }
    }
}
