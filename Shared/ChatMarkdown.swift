import Foundation
import ParolaCore

enum ChatMarkdown {
    typealias Block = MarkdownBlock<AttributedString>

    /// A finished text as the blocks to draw. `marking` has the last word on every run of words, a table's cells included.
    static func blocks(_ text: String, marking: (AttributedString) -> AttributedString = { $0 }) -> [Block] {
        var blocks: [Block] = []
        for block in Markdown.blocks(in: text) {
            join(block.map { words, _ in marking(Markdown.inline(words)) }, onto: &blocks)
        }
        trimEnd(of: &blocks)
        return blocks
    }

    /// Paragraphs in a row become one text again, so plain text is drawn and selected as a whole.
    static func join(_ block: Block, onto blocks: inout [Block]) {
        switch (blocks.last, block) {
        case (.text(let before), .text(let words)):
            blocks[blocks.count - 1] = .text(before + words)
        case (.heading, .rule):
            break
        default:
            trimEnd(of: &blocks)
            blocks.append(block)
        }
    }

    static func trimEnd(of blocks: inout [Block]) {
        guard case .text(let words) = blocks.last,
              let last = words.characters.lastIndex(where: { !$0.isWhitespace }) else { return }
        blocks[blocks.count - 1] = .text(AttributedString(words[words.startIndex...last]))
    }

    /// The blocks as VoiceOver reads them: the words without their marks, a list or a table one row to a line.
    static func spoken(_ blocks: [Block]) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case .text(let words), .heading(_, let words): String(words.characters)
            case .list(let items): items.map(spoken).joined(separator: "\n")
            case .quote(let blocks): spoken(blocks)
            case .code(let text): text
            case .table(let table): ([table.header] + table.rows).map(spoken).joined(separator: "\n")
            case .rule: nil
            }
        }.joined(separator: "\n")
    }

    private static func spoken(_ item: MarkdownListItem<AttributedString>) -> String {
        let words = String(item.words.characters)
        return switch item.marker {
        case .bullet: words
        case .number(let number, let close): "\(number)\(close) \(words)"
        case .box(let checked): (checked ? String(localized: "Completed") : String(localized: "To do")) + ": " + words
        }
    }

    private static func spoken(_ row: [AttributedString]) -> String {
        row.map { String($0.characters) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
