import CoreGraphics
import ParolaCore

enum SpeakerBandGeometry {
    /// The cut between two speakers' spans that touch.
    static let seam: CGFloat = 1

    /// Each span's left and right edge along a track `width` wide, a seam short of a touching next span unless that leaves it under two points.
    static func edges(_ drawn: [SpeakerSpan], duration: Double, width: CGFloat, inset: CGFloat) -> [ClosedRange<CGFloat>] {
        func position(_ time: Double) -> CGFloat {
            inset + CGFloat(min(max(0, time / duration), 1)) * max(0, width - 2 * inset)
        }
        let lefts = drawn.map { position($0.start) }
        return drawn.indices.map { index in
            var right = position(drawn[index].end)
            if index + 1 < drawn.count, lefts[index + 1] - right < seam {
                right = max(min(right, lefts[index + 1] - seam), min(right, lefts[index] + 2))
            }
            return lefts[index]...max(lefts[index] + 1, right)
        }
    }
}
