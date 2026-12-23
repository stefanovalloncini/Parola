import SwiftUI
import ParolaCore

/// What a model wrote, with its Markdown drawn in the body font at the reader's text size.
struct ReplyText: View {
    let blocks: [ChatMarkdown.Block]
    var fillsWidth = true
    var isSelectable = true
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 17
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MarkdownView(blocks: blocks, style: MarkdownStyle(
            size: size,
            leading: 0,
            text: .body,
            strong: .headline,
            heading: .title3.weight(.semibold),
            code: .system(.subheadline, design: .monospaced),
            quiet: .secondary,
            line: Color(uiColor: .separator),
            well: Color(uiColor: .tertiarySystemFill),
            fillsWidth: fillsWidth,
            isSelectable: isSelectable,
            deepestIndent: typeSize.isAccessibilitySize ? 1 : 5,
            columnEms: 5,
            widestColumn: 240
        ))
    }
}
