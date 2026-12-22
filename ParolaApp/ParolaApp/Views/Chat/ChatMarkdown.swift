import SwiftUI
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
    fileprivate static func join(_ block: Block, onto blocks: inout [Block]) {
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

    fileprivate static func trimEnd(of blocks: inout [Block]) {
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

    /// A reply still arriving: the settled words as Markdown, the last word and any span still open as plain text in the live ink.
    static func streaming(_ text: String) -> AttributedString {
        let parts = split(text)
        var result = Markdown.inline(String(parts.settled))
        var tail = AttributedString(String(parts.tail))
        tail.foregroundColor = DS.Color.liveTail
        result.append(tail)
        return result
    }

    static func split(_ text: String) -> (settled: Substring, tail: Substring) {
        guard let lastSpace = text.lastIndex(where: \.isWhitespace) else { return (text[..<text.startIndex], text[...]) }
        var cut = text.index(after: lastSpace)
        if let open = openSpan(in: text[..<cut]) { cut = open }
        return (text[..<cut], text[cut...])
    }

    /// Where the earliest span that the text so far never closes begins: a code run, bold, italic or a link.
    private static func openSpan(in head: Substring) -> String.Index? {
        var ticks: [String.Index] = []
        var doubles: [String.Index] = []
        var singles: [String.Index] = []
        var index = head.startIndex
        while index < head.endIndex {
            let character = head[index]
            if character == "`" {
                ticks.append(index)
            } else if character == "*" {
                let next = head.index(after: index)
                if next < head.endIndex, head[next] == "*" {
                    doubles.append(index)
                    index = head.index(after: next)
                    continue
                }
                let multiplies = index > head.startIndex && head[head.index(before: index)].isWholeNumber
                    && next < head.endIndex && head[next].isWholeNumber
                if !multiplies { singles.append(index) }
            }
            index = head.index(after: index)
        }
        var open: [String.Index] = []
        for marks in [ticks, doubles, singles] where marks.count % 2 == 1 {
            if let last = marks.last { open.append(last) }
        }
        if let bracket = head.lastIndex(of: "[") {
            let rest = head[bracket...]
            if !rest.contains("]") || (rest.contains("](") && !rest.contains(")")) { open.append(bracket) }
        }
        return open.min()
    }
}

/// A reply still arriving as the blocks to draw: those that have ended are read once, the last one again with each piece.
struct ArrivingMarkdown {
    private var stream = MarkdownStream()
    private var settled: [ChatMarkdown.Block] = []
    private var settledCount = 0

    mutating func append(_ piece: String) -> [ChatMarkdown.Block] {
        stream.append(piece)
        for block in stream.settled.dropFirst(settledCount) {
            ChatMarkdown.join(block.map { words, _ in Markdown.inline(words) }, onto: &settled)
        }
        settledCount = stream.settled.count
        var shown = settled
        if let live = stream.live {
            let block = live.map { words, isLast in isLast ? ChatMarkdown.streaming(words) : Markdown.inline(words) }
            ChatMarkdown.join(block, onto: &shown)
        }
        ChatMarkdown.trimEnd(of: &shown)
        return shown
    }
}
