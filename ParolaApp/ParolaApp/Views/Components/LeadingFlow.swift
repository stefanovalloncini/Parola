import SwiftUI

/// Lays its subviews out from the leading edge, wrapping to the next row when the proposed width runs out.
struct LeadingFlow: Layout {
    var spacing: CGFloat = DS.Spacing.tight
    /// The gap between rows when it differs from the gap between items, so a reading surface can set its leading.
    var rowSpacing: CGFloat?

    private var rowGap: CGFloat { rowSpacing ?? spacing }

    func makeCache(subviews: Subviews) -> FlowRows.Cache {
        FlowRows.Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout FlowRows.Cache, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout FlowRows.Cache) -> CGSize {
        FlowRows.size(of: rows(within: proposal.width ?? .infinity, of: cache), spacing: rowGap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout FlowRows.Cache) {
        var y = bounds.minY
        let sizes = fitted(cache.sizes, to: bounds.width)
        for row in rows(within: bounds.width, of: cache) {
            var x = bounds.minX
            for index in row.indices {
                let size = sizes[index]
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + rowGap
        }
    }

    private func rows(within limit: CGFloat, of cache: FlowRows.Cache) -> [FlowRows.Row] {
        FlowRows.rows(sizes: fitted(cache.sizes, to: limit), limit: limit, spacing: spacing)
    }

    /// An item wider than the flow is offered the flow's width, so its text ends in "…" instead of running past the edge.
    private func fitted(_ sizes: [CGSize], to limit: CGFloat) -> [CGSize] {
        sizes.map { CGSize(width: min($0.width, limit), height: $0.height) }
    }
}
