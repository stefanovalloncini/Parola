import SwiftUI

enum ChatMarkdown {
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    /// A reply still arriving: the settled words as Markdown, the last word and any span still open as plain text in the live ink.
    static func streaming(_ text: String) -> AttributedString {
        let parts = split(text)
        var result = attributed(String(parts.settled))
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
                singles.append(index)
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
