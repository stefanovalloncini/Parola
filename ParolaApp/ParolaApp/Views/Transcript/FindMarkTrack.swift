import AppKit
import SwiftUI

extension View {
    func findMarks(_ find: TranscriptFinder) -> some View {
        overlay(alignment: .trailing) { FindMarkTrack(find: find) }
    }
}

/// Every Find match as a tick in a thin track left of the scroller, the current one larger; a click jumps to the tick under it.
/// Rows below the fold aren't laid out, so a tick sits at its match's share of the transcript's text, not at a measured row.
struct FindMarkTrack: View {
    let find: TranscriptFinder

    @State private var height: CGFloat = 0

    private static let width: CGFloat = 12
    private static let trackInset: CGFloat = 8
    private static let endInset: CGFloat = 6
    static let hitSlop: CGFloat = 6
    static let tick = Color(red: 0.85, green: 0.64, blue: 0)

    var body: some View {
        let fractions = find.isOpen ? find.markFractions : []
        let current = find.currentMatchIndex
        if !fractions.isEmpty {
            Canvas { context, size in
                let span = max(size.height - 2 * Self.endInset, 1)
                for (index, fraction) in fractions.enumerated() where index != current {
                    let y = Self.endInset + fraction * span
                    context.fill(
                        Path(roundedRect: CGRect(x: 2, y: y - 1.5, width: size.width - 4, height: 3), cornerRadius: 1.5),
                        with: .color(Self.tick)
                    )
                }
                if fractions.indices.contains(current) {
                    let y = Self.endInset + fractions[current] * span
                    context.fill(
                        Path(roundedRect: CGRect(x: 0, y: y - 2.5, width: size.width, height: 5), cornerRadius: 2.5),
                        with: .color(DS.Color.findCurrent)
                    )
                }
            }
            .frame(width: Self.width)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .contentShape(Rectangle())
            .onTapGesture { point in
                if let index = Self.markIndex(at: point.y, fractions: fractions, height: height) { find.select(matchAt: index) }
            }
            .accessibilityHidden(true)
            .padding(.vertical, Self.trackInset)
            .padding(.trailing, NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle))
        }
    }

    /// The tick nearest `y` within a few points, or nil.
    static func markIndex(at y: CGFloat, fractions: [Double], height: CGFloat) -> Int? {
        let span = max(height - 2 * endInset, 1)
        return FindTickHit.nearest(to: y, positions: fractions.map { endInset + CGFloat($0) * span }, slop: hitSlop)
    }
}

/// The one rule for a click on a track of Find ticks: the nearest tick within `slop` points, the earlier of two at one spot.
enum FindTickHit {
    static func nearest(to point: CGFloat, positions: [CGFloat?], slop: CGFloat) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, position) in positions.enumerated() {
            guard let position else { continue }
            let distance = abs(position - point)
            if distance <= slop, distance < (best?.distance ?? .infinity) { best = (index, distance) }
        }
        return best?.index
    }
}
