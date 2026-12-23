import SwiftUI
import ParolaCore

/// What Markdown takes from the page it sits on. Fonts and inks are the page's own; spacing, list marks and columns follow `size`.
struct MarkdownStyle: Equatable {
    /// The text's size in points.
    let size: CGFloat
    let leading: CGFloat
    let text: Font
    let strong: Font
    /// Levels 1 to 3; deeper headings are drawn in `strong`.
    let heading: Font
    let code: Font
    /// Quotes and list marks.
    let quiet: Color
    let line: Color
    let well: Color
    /// False where a short text sits in a bubble of its own width.
    var fillsWidth = true
    /// False where a long press opens a menu for the whole text.
    var isSelectable = true
    /// Lists nested further than this stay at its indent.
    var deepestIndent = 5
    /// The room for each column, in ems, under which a table scrolls instead of wrapping its cells.
    var columnEms: CGFloat = 6
    /// What a column takes at most in a table that scrolls.
    var widestColumn: CGFloat = .infinity

    var itemGap: CGFloat { scaled(8) }
    var gapOverHeading: CGFloat { scaled(32) }
    var gapUnderHeading: CGFloat { scaled(8) }

    func heading(level: Int) -> Font { level <= 3 ? heading : strong }

    /// Air above a block. Paragraphs in a row are one block and keep the blank lines they were typed with.
    func gap(from previous: MarkdownBlock<AttributedString>, to block: MarkdownBlock<AttributedString>) -> CGFloat {
        switch (previous, block) {
        case (.heading, _): gapUnderHeading
        case (_, .heading): gapOverHeading
        case (.text, .list): scaled(10)
        default: (size * 1.2 + leading).rounded()
        }
    }

    /// Spacings are drawn for text at 17 points.
    func scaled(_ points: CGFloat) -> CGFloat {
        (points * size / 17).rounded()
    }
}

/// Headings, lists, tables, code, quotes and rules as a page draws them. Text without any is one `Text`, in the ink set around it.
/// It starts from the side its words do, whatever the interface's: an Arabic or Hebrew list hangs from the right.
struct MarkdownView: View {
    let blocks: [MarkdownBlock<AttributedString>]
    let style: MarkdownStyle

    var body: some View {
        MarkdownBlocks(blocks: blocks, style: style)
            .environment(\.layoutDirection, Self.direction(of: blocks))
    }

    static func direction(of blocks: [MarkdownBlock<AttributedString>]) -> LayoutDirection {
        guard let letter = blocks.lazy.compactMap(firstLetter).first else { return .leftToRight }
        return switch letter.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: .rightToLeft
        default: .leftToRight
        }
    }

    private static func firstLetter(of block: MarkdownBlock<AttributedString>) -> Unicode.Scalar? {
        switch block {
        case .text(let words), .heading(_, let words): firstLetter(in: [words])
        case .list(let items): firstLetter(in: items.map(\.words))
        case .quote(let blocks): blocks.lazy.compactMap(firstLetter).first
        case .table(let table): firstLetter(in: table.header + table.rows.joined())
        case .code, .rule: nil
        }
    }

    private static func firstLetter(in texts: [AttributedString]) -> Unicode.Scalar? {
        texts.lazy.compactMap { $0.unicodeScalars.first(where: \.properties.isAlphabetic) }.first
    }
}

private struct MarkdownBlocks: View {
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
        .frame(maxWidth: style.fillsWidth ? .infinity : nil, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock<AttributedString>
    let style: MarkdownStyle

    var body: some View {
        switch block {
        case .text(let words):
            MarkdownWords(words: words, font: style.text, leading: style.leading, isSelectable: style.isSelectable)
        case .heading(let level, let words):
            MarkdownWords(words: words, font: style.heading(level: level), leading: style.leading, isSelectable: style.isSelectable)
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            MarkdownList(items: items, style: style)
        case .quote(let blocks):
            MarkdownBlocks(blocks: blocks, style: style)
                .foregroundStyle(style.quiet)
                .padding(.leading, style.scaled(16))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(style.line)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(style.code)
                    .lineSpacing(2)
                    .modifier(SelectableText(isOn: style.isSelectable))
                    .fixedSize()
                    .padding(12)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            #if os(iOS)
            .scrollIndicatorsFlash(onAppear: true)
            #endif
            .modifier(CodeWell(fill: style.well, line: style.line))
            .environment(\.layoutDirection, .leftToRight)
        case .table(let table):
            MarkdownTableView(table: table, style: style)
        case .rule:
            Hairline(color: style.line)
        }
    }
}

private struct MarkdownWords: View {
    let words: AttributedString
    let font: Font
    let leading: CGFloat
    let isSelectable: Bool

    var body: some View {
        Text(words)
            .font(font)
            .lineSpacing(leading)
            .modifier(SelectableText(isOn: isSelectable))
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
                        .foregroundStyle(style.quiet)
                        .fixedSize()
                        .frame(width: column, alignment: .leading)
                    MarkdownWords(words: item.words, font: style.text, leading: style.leading, isSelectable: style.isSelectable)
                }
                .padding(.leading, CGFloat(min(item.level, style.deepestIndent)) * column)
                #if os(iOS)
                .accessibilityElement(children: .combine)
                #endif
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
            cells(columnWidth: style.size * style.columnEms)
            ScrollView(.horizontal) {
                cells(columnWidth: min(style.size * 10, style.widestColumn))
                    .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            #if os(iOS)
            .scrollIndicatorsFlash(onAppear: true)
            #endif
        }
    }

    private func cells(columnWidth: CGFloat) -> some View {
        MarkdownTableLayout(
            alignments: table.alignments,
            columnWidth: columnWidth,
            columnGap: (style.size * 1.4).rounded(),
            rowGap: style.scaled(8)
        ) {
            ForEach(Array((table.header + table.rows.joined()).enumerated()), id: \.offset) { index, words in
                MarkdownWords(
                    words: words, font: index < table.header.count ? style.strong : style.text, leading: style.leading,
                    isSelectable: style.isSelectable
                )
                .multilineTextAlignment(textAlignment(table.alignments[index % table.header.count]))
                .accessibilityAddTraits(index < table.header.count ? .isHeader : [])
            }
            ForEach(table.rows.indices, id: \.self) { _ in Hairline(color: style.line) }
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

private struct SelectableText: ViewModifier {
    let isOn: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn { content.textSelection(.enabled) } else { content }
    }
}

private struct CodeWell: ViewModifier {
    let fill: Color
    let line: Color
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .background(shape.fill(fill))
            .overlay {
                if contrast == .increased { shape.strokeBorder(line, lineWidth: 1) }
            }
    }
}

private struct Hairline: View {
    let color: Color
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1 / displayScale)
            .accessibilityHidden(true)
    }
}
