import SwiftUI
import ParolaCore

/// What a model wrote, with its Markdown drawn in the body font at the reader's text size.
struct ReplyText: View {
    let text: String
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
        .environment(\.layoutDirection, Self.direction(of: text))
    }

    /// The side the words start from, whatever the interface's: an Arabic or Hebrew list hangs from the right.
    static func direction(of text: String) -> LayoutDirection {
        guard let letter = text.unicodeScalars.first(where: \.properties.isAlphabetic) else { return .leftToRight }
        return switch letter.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: .rightToLeft
        default: .leftToRight
        }
    }
}
