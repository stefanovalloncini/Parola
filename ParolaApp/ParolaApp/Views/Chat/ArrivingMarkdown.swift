import SwiftUI
import ParolaCore

extension ChatMarkdown {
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
