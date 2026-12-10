import SwiftUI
import ParolaCore

struct SpeakerBandStrip: View, Equatable {
    let spans: [SpeakerSpan]
    let duration: Double
    let slots: [String: Int]

    var body: some View {
        Canvas { context, size in
            let drawn = SpeakerTimeline.drawn(spans, duration: duration, points: Double(size.width))
            let edges = SpeakerBandGeometry.edges(drawn, duration: duration, width: size.width, inset: 0)
            for (span, edge) in zip(drawn, edges) {
                let rect = CGRect(x: edge.lowerBound, y: 0, width: edge.upperBound - edge.lowerBound, height: size.height)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2),
                    with: .color(DS.speakerColor(for: span.speaker, slots: slots))
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
