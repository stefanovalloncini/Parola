import Foundation
import Testing

@testable import ParolaCore

@Suite("Markdown blocks")
struct MarkdownBlockTests {
    private static let reply = """
    Here is what was decided:

    ## Decisions
    - **Launch** moves to Friday
      - Sam tells the press
        before noon
    - [x] Budget approved
    1. Draft the note
    1. Send it

    | Who | Hours |
    |:---|---:|
    | Sam \\| Ana | 10 |
    | Maria |

    > Not before Friday.

    ```swift
      let day = "- Friday"
    ```
    ---
    2026. A year, [1] and 2 * 3 * 4.
    """

    @Test("a model's reply comes apart into its blocks, and none of its words is lost")
    func realisticReply() {
        #expect(Markdown.blocks(in: Self.reply) == [
            .text("Here is what was decided:\n\n"),
            .heading(level: 2, words: "Decisions"),
            .list([
                MarkdownListItem(marker: .bullet, level: 0, words: "**Launch** moves to Friday"),
                MarkdownListItem(marker: .bullet, level: 1, words: "Sam tells the press\nbefore noon"),
                MarkdownListItem(marker: .box(checked: true), level: 0, words: "Budget approved"),
                MarkdownListItem(marker: .number(1), level: 0, words: "Draft the note"),
                MarkdownListItem(marker: .number(2), level: 0, words: "Send it"),
            ]),
            .table(MarkdownTable(
                alignments: [.leading, .trailing],
                header: ["Who", "Hours"],
                rows: [["Sam | Ana", "10"], ["Maria", ""]]
            )),
            .quote([.text("Not before Friday.")]),
            .code("  let day = \"- Friday\""),
            .rule,
            .text("2026. A year, [1] and 2 * 3 * 4."),
        ])
    }

    @Test("a paragraph saved with its heading run into it is not drawn as a heading")
    func flattenedParagraph() {
        let saved = "## The light The keeper has looked after the lamp for nineteen years.\n\n## The log books"
        #expect(Markdown.blocks(in: saved) == [
            .text("The light The keeper has looked after the lamp for nineteen years.\n\n"),
            .heading(level: 2, words: "The log books"),
        ])
    }

    @Test("plain text keeps every line break and space, and a line that looks like a link's address keeps its words")
    func plainTextStaysAsTyped() {
        let plain = "One line\nanother  line\n\n\n  Third, 5 - 3\n\n12:30 lunch"
        let paragraphs = Markdown.blocks(in: plain).map { block in
            if case .text(let words) = block { String(Markdown.inline(words).characters) } else { "not text" }
        }
        #expect(paragraphs.count == 3)
        #expect(paragraphs.joined() == plain)
        #expect(String(Markdown.inline("[00:12]: Intro\n[1]: https://example.com").characters) == "[00:12]: Intro\n[1]: https://example.com")
    }

    @Test("a reply read letter by letter never shows a block in two shapes, a half-arrived table and list included")
    func arrivingBlocksKeepTheirShape() {
        func shape(_ block: MarkdownBlock<String>) -> String { String("\(block)".prefix { $0 != "(" }) }
        var stream = MarkdownStream()
        var shapes: [Int: Set<String>] = [:]
        for letter in Self.reply {
            let before = stream.settled
            stream.append(String(letter))
            #expect(Array(stream.settled.prefix(before.count)) == before)
            if let live = stream.live { shapes[stream.settled.count, default: []].insert(shape(live)) }
        }
        #expect(shapes.values.allSatisfy { $0.count == 1 }, "\(shapes)")
        #expect(stream.settled + [stream.live].compactMap(\.self) == Markdown.blocks(in: Self.reply))
    }

    @Test("a line of two thousand quote marks nests eight deep and keeps the rest as typed")
    func quotesStopNesting() {
        var blocks = Markdown.blocks(in: String(repeating: ">", count: 2000) + " end")
        var depth = 0
        while case .quote(let inner)? = blocks.first {
            depth += 1
            blocks = inner
        }
        #expect(depth == 8)
        #expect(blocks == [.text(String(repeating: ">", count: 1992) + " end")])
    }
}
