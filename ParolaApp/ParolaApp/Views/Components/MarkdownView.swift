import SwiftUI
import ParolaCore

/// The type sizes Markdown takes from the place it sits in.
struct MarkdownStyle: Equatable {
    let size: CGFloat
    let headingSize: CGFloat
    let leading: CGFloat
    let serif: Bool

    /// Sheets and cards: the body font.
    static let body = MarkdownStyle(size: 13, headingSize: 15, leading: 0, serif: false)

    /// Pages that read like the transcript, at its size step and in its face.
    static func reading(_ step: TranscriptTextStep, serif: Bool) -> MarkdownStyle {
        MarkdownStyle(
            size: step.points,
            headingSize: TranscriptTextStep(step.value + 1).points,
            leading: step.leading,
            serif: serif
        )
    }

    var text: Font { .system(size: size, design: design) }
    var strong: Font { .system(size: size, weight: .semibold, design: design) }
    var code: Font { .system(size: (size * 0.88).rounded(), design: .monospaced) }
    var itemGap: CGFloat { scaled(DS.Spacing.small) }

    func heading(level: Int) -> Font {
        .system(size: level <= 3 ? headingSize : size, weight: .semibold, design: design)
    }

    /// Air above a block. Paragraphs in a row are one block and keep the blank lines they were typed with.
    func gap(from previous: MarkdownBlock<AttributedString>, to block: MarkdownBlock<AttributedString>) -> CGFloat {
        switch (previous, block) {
        case (.heading, _): scaled(DS.Spacing.small)
        case (_, .heading): scaled(DS.Spacing.xlarge - DS.Spacing.tight)
        case (.text, .list): scaled(DS.Spacing.small + DS.Spacing.hair)
        default: (size * 1.2 + leading).rounded()
        }
    }

    /// Spacings are drawn for the transcript's regular size.
    func scaled(_ points: CGFloat) -> CGFloat {
        (points * size / TranscriptTextStep.regularPoints).rounded()
    }

    private var design: Font.Design { serif ? .serif : .default }
}

/// Markdown from its source, read again only when the source changes.
struct MarkdownText: View {
    let text: String
    let style: MarkdownStyle

    var body: some View {
        MarkdownView(blocks: ChatMarkdown.blocks(text), style: style)
    }
}

/// Headings, lists, tables, code, quotes and rules as a page draws them. Text without any is one `Text`, in the ink set around it.
struct MarkdownView: View {
    let blocks: [MarkdownBlock<AttributedString>]
    let style: MarkdownStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block, style: style)
                    .padding(.top, index == 0 ? 0 : style.gap(from: blocks[index - 1], to: block))
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock<AttributedString>
    let style: MarkdownStyle

    var body: some View {
        switch block {
        case .text(let words):
            MarkdownWords(words: words, font: style.text, leading: style.leading)
        case .heading(let level, let words):
            MarkdownWords(words: words, font: style.heading(level: level), leading: style.leading)
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            MarkdownList(items: items, style: style)
        case .quote(let blocks):
            MarkdownView(blocks: blocks, style: style)
                .foregroundStyle(DS.Color.secondaryText)
                .padding(.leading, style.scaled(DS.Spacing.medium))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(DS.Palette.divider)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(style.code)
                    .lineSpacing(DS.Spacing.hair)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(DS.Spacing.regular)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .wellBackground(radius: DS.Radius.tile)
        case .table(let table):
            MarkdownTableView(table: table, style: style)
        case .rule:
            Hairline()
        }
    }
}

private struct MarkdownWords: View {
    let words: AttributedString
    let font: Font
    let leading: CGFloat

    var body: some View {
        Text(words)
            .font(font)
            .lineSpacing(leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MarkdownList: View {
    let items: [MarkdownListItem<AttributedString>]
    let style: MarkdownStyle

    var body: some View {
        let column = markerColumn
        VStack(alignment: .leading, spacing: style.itemGap) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    marker(item.marker)
                        .font(style.text)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize()
                        .frame(width: column, alignment: .leading)
                    MarkdownWords(words: item.words, font: style.text, leading: style.leading)
                }
                .padding(.leading, CGFloat(min(item.level, 5)) * column)
            }
        }
    }

    @ViewBuilder
    private func marker(_ marker: MarkdownMarker) -> some View {
        switch marker {
        case .bullet:
            Text(verbatim: "•")
                .accessibilityHidden(true)
        case .number(let number, let close):
            Text(verbatim: "\(number)\(close)")
                .monospacedDigit()
        case .box(let checked):
            Image(systemName: checked ? "checkmark.square" : "square")
                .imageScale(.small)
                .accessibilityLabel(checked ? "Completed" : "To do")
        }
    }

    /// One width for the whole list, so every line hangs from the same edge and a nested one starts under its parent's words.
    private var markerColumn: CGFloat {
        let widths = items.map { item -> CGFloat in
            switch item.marker {
            case .bullet: 0.95
            case .number(let number, _): 0.75 + 0.62 * CGFloat(String(number).count)
            case .box: 1.4
            }
        }
        return (style.size * (widths.max() ?? 0)).rounded()
    }
}

private struct MarkdownTableView: View {
    let table: MarkdownTable<AttributedString>
    let style: MarkdownStyle

    /// As wide as its words, wrapped when the page is narrower, and in a view that scrolls sideways once a column would be too narrow to read.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            cells(columnWidth: style.size * 6)
            ScrollView(.horizontal) {
                cells(columnWidth: style.size * 10)
                    .padding(.bottom, DS.Spacing.regular)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    private func cells(columnWidth: CGFloat) -> some View {
        MarkdownTableLayout(
            alignments: table.alignments,
            columnWidth: columnWidth,
            columnGap: (style.size * 1.4).rounded(),
            rowGap: style.scaled(DS.Spacing.small)
        ) {
            ForEach(Array((table.header + table.rows.joined()).enumerated()), id: \.offset) { index, words in
                MarkdownWords(words: words, font: index < table.header.count ? style.strong : style.text, leading: style.leading)
                    .multilineTextAlignment(textAlignment(table.alignments[index % table.header.count]))
                    .accessibilityAddTraits(index < table.header.count ? .isHeader : [])
            }
            ForEach(table.rows.indices, id: \.self) { _ in Hairline() }
        }
    }

    private func textAlignment(_ alignment: MarkdownAlignment) -> TextAlignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Places a table's cells, row by row, and then one line above each row but the first. `Grid` gives every column that wraps
/// the same share and leaves the room short columns don't need empty; here the long ones take it.
private struct MarkdownTableLayout: Layout {
    let alignments: [MarkdownAlignment]
    /// What a column takes at most when the table may choose its own width.
    let columnWidth: CGFloat
    let columnGap: CGFloat
    let rowGap: CGFloat

    /// The width each column needs to show its longest cell on one line.
    func makeCache(subviews: Subviews) -> [CGFloat] {
        let cells = cells(of: subviews)
        return alignments.indices.map { column in
            stride(from: column, to: cells.count, by: alignments.count)
                .map { cells[$0].sizeThatFits(.unspecified).width.rounded(.up) }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) -> CGSize {
        let own = columnWidth * CGFloat(alignments.count) + gaps
        let widths = widths(in: proposal.width.map { $0.isFinite ? $0 : own } ?? own, needed: cache)
        let heights = heights(of: cells(of: subviews), widths: widths)
        return CGSize(
            width: widths.reduce(gaps, +),
            height: heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * rowGap * 2
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat]) {
        let widths = widths(in: bounds.width, needed: cache)
        let cells = cells(of: subviews)
        let lines = subviews.suffix(from: cells.endIndex)
        var top = bounds.minY
        for (row, height) in heights(of: cells, widths: widths).enumerated() {
            if row > 0 {
                lines[lines.startIndex + row - 1].place(
                    at: CGPoint(x: bounds.minX, y: top - rowGap), proposal: ProposedViewSize(width: bounds.width, height: nil)
                )
            }
            var left = bounds.minX
            for (column, width) in widths.enumerated() {
                let anchor: UnitPoint = switch alignments[column] {
                case .leading: .topLeading
                case .center: .top
                case .trailing: .topTrailing
                }
                cells[row * widths.count + column].place(
                    at: CGPoint(x: left + width * anchor.x, y: top), anchor: anchor, proposal: ProposedViewSize(width: width, height: nil)
                )
                left += width + columnGap
            }
            top += height + rowGap * 2
        }
    }

    private var gaps: CGFloat { columnGap * CGFloat(max(0, alignments.count - 1)) }

    /// The cells come first: one row of them more than there are lines.
    private func cells(of subviews: Subviews) -> Subviews.SubSequence {
        let rows = (subviews.count + 1) / (alignments.count + 1)
        return subviews.prefix(rows * alignments.count)
    }

    /// Narrowest first: a column that needs less than an even share leaves the rest to the wider ones.
    private func widths(in available: CGFloat, needed: [CGFloat]) -> [CGFloat] {
        var widths = needed
        var left = max(0, available - gaps)
        for (done, column) in needed.indices.sorted(by: { needed[$0] < needed[$1] }).enumerated() {
            widths[column] = min(needed[column], left / CGFloat(needed.count - done))
            left -= widths[column]
        }
        return widths
    }

    private func heights(of cells: Subviews.SubSequence, widths: [CGFloat]) -> [CGFloat] {
        stride(from: 0, to: cells.count, by: widths.count).map { start in
            widths.indices.map { cells[start + $0].sizeThatFits(ProposedViewSize(width: widths[$0], height: nil)).height }.max() ?? 0
        }
    }
}

private struct Hairline: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(DS.Palette.divider)
            .frame(height: 1 / displayScale)
            .accessibilityHidden(true)
    }
}
