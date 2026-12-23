import SwiftUI
import ParolaCore

/// Markdown from its source, read again only when the source changes.
struct MarkdownText: View {
    let text: String
    let style: MarkdownStyle

    var body: some View {
        MarkdownView(blocks: ChatMarkdown.blocks(text), style: style)
    }
}

@MainActor
extension MarkdownStyle {
    /// Sheets and cards: the body font.
    static var body: MarkdownStyle { MarkdownStyle(size: 13, headingSize: 15, leading: 0, design: .default) }

    /// Pages that read like the transcript, at its size step and in its face.
    static func reading(_ step: TranscriptTextStep, serif: Bool) -> MarkdownStyle {
        MarkdownStyle(
            size: step.points,
            headingSize: TranscriptTextStep(step.value + 1).points,
            leading: step.leading,
            design: serif ? .serif : .default
        )
    }

    private init(size: CGFloat, headingSize: CGFloat, leading: CGFloat, design: Font.Design) {
        self.init(
            size: size,
            leading: leading,
            text: .system(size: size, design: design),
            strong: .system(size: size, weight: .semibold, design: design),
            heading: .system(size: headingSize, weight: .semibold, design: design),
            code: .system(size: (size * 0.88).rounded(), design: .monospaced),
            quiet: DS.Color.secondaryText,
            line: DS.Palette.divider,
            well: DS.Palette.surfaceElevated
        )
    }
}
