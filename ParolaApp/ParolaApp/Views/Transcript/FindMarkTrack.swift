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
    private static let hitSlop: CGFloat = 6
    private static let tick = Color(red: 0.85, green: 0.64, blue: 0)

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

    /// The tick nearest `y` within a few points, or nil. `fractions` run in match order, so they're sorted.
    static func markIndex(at y: CGFloat, fractions: [Double], height: CGFloat) -> Int? {
        guard !fractions.isEmpty else { return nil }
        let span = max(height - 2 * endInset, 1)
        let position = Double((y - endInset) / span)
        var low = 0
        var high = fractions.count
        while low < high {
            let mid = (low + high) / 2
            if fractions[mid] < position { low = mid + 1 } else { high = mid }
        }
        let candidates = [low - 1, low].filter { fractions.indices.contains($0) }
        guard let best = candidates.min(by: { abs(fractions[$0] - position) < abs(fractions[$1] - position) }) else { return nil }
        return abs(CGFloat(fractions[best] - position)) * span <= hitSlop ? best : nil
    }
}
