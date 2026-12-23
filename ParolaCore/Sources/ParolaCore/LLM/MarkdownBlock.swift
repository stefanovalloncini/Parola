import Foundation

/// One block of a Markdown text. `Words` is the source with its inline marks, or whatever a view draws them as.
public enum MarkdownBlock<Words> {
    /// One paragraph as typed, with the line breaks in it and the blank lines after it, so paragraphs in a row join back into their source.
    case text(Words)
    case heading(level: Int, words: Words)
    case list([MarkdownListItem<Words>])
    case quote([MarkdownBlock<Words>])
    case code(String)
    case table(MarkdownTable<Words>)
    case rule
}

public enum MarkdownMarker: Hashable, Sendable {
    case bullet
    /// `close` is the mark typed after it: "." or ")".
    case number(Int, close: Character = ".")
    case box(checked: Bool)
}

public struct MarkdownListItem<Words> {
    public let marker: MarkdownMarker
    /// 0 for the outermost list.
    public let level: Int
    public var words: Words

    public init(marker: MarkdownMarker, level: Int, words: Words) {
        self.marker = marker
        self.level = level
        self.words = words
    }
}

public enum MarkdownAlignment: Hashable, Sendable {
    case leading, center, trailing
}

/// Every row holds one cell per column; a cell the source left out is empty.
public struct MarkdownTable<Words> {
    public let alignments: [MarkdownAlignment]
    public let header: [Words]
    public let rows: [[Words]]

    public init(alignments: [MarkdownAlignment], header: [Words], rows: [[Words]]) {
        self.alignments = alignments
        self.header = header
        self.rows = rows
    }
}

extension MarkdownBlock: Equatable where Words: Equatable {}
extension MarkdownBlock: Sendable where Words: Sendable {}
extension MarkdownListItem: Equatable where Words: Equatable {}
extension MarkdownListItem: Sendable where Words: Sendable {}
extension MarkdownTable: Equatable where Words: Equatable {}
extension MarkdownTable: Sendable where Words: Sendable {}

extension MarkdownBlock {
    /// The same block with its words changed. `isLast` marks the running words the block ends on, the ones a text still arriving adds to.
    public func map<Other>(_ change: (_ words: Words, _ isLast: Bool) -> Other) -> MarkdownBlock<Other> {
        switch self {
        case .text(let words):
            return .text(change(words, true))
        case .heading(let level, let words):
            return .heading(level: level, words: change(words, true))
        case .list(let items):
            return .list(items.enumerated().map { index, item in
                MarkdownListItem<Other>(marker: item.marker, level: item.level, words: change(item.words, index == items.count - 1))
            })
        case .quote(let blocks):
            return .quote(blocks.enumerated().map { index, block in
                block.map { change($0, $1 && index == blocks.count - 1) }
            })
        case .code(let text):
            return .code(text)
        case .table(let table):
            return .table(MarkdownTable<Other>(
                alignments: table.alignments,
                header: table.header.map { change($0, false) },
                rows: table.rows.map { row in row.map { change($0, false) } }
            ))
        case .rule:
            return .rule
        }
    }
}

public enum Markdown {
    /// The blocks of a finished text. A line break stays a line break, and words that aren't in a block come back as typed.
    public static func blocks(in text: String) -> [MarkdownBlock<String>] {
        var reader = MarkdownReader(text, isArriving: false)
        return reader.read().map(\.block)
    }

    /// One block's words with their bold, italic, code and links read, and their white space kept.
    public static func inline(_ words: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: shielded(words), options: options)) ?? AttributedString(words)
    }

    /// The marks Foundation would misread, escaped outside code: a line like "[00:12]: Intro", which it takes for the address of
    /// a link and drops, and the "*" in "2*3*4".
    private static func shielded(_ words: String) -> String {
        guard words.contains("]:") || words.contains("*") else { return words }
        var out = ""
        var rest = words[...]
        var startsLine = true
        while let mark = rest.first {
            if mark == "`" {
                let ticks = rest.prefix { $0 == "`" }
                let end = rest.dropFirst(ticks.count).firstRange(of: ticks)?.upperBound ?? ticks.endIndex
                out += rest[..<end]
                rest = rest[end...]
                startsLine = false
                continue
            }
            if mark == "\\" {
                out += rest.prefix(2)
                rest = rest.dropFirst(2)
                startsLine = false
                continue
            }
            if mark == "[", startsLine, let close = rest.firstIndex(where: { $0 == "]" || $0.isNewline }), rest[close...].hasPrefix("]:") {
                out += "\\"
            } else if mark == "*", out.last?.isWholeNumber == true, rest.dropFirst().first?.isWholeNumber == true {
                out += "\\"
            }
            out.append(mark)
            rest = rest.dropFirst()
            startsLine = mark.isNewline || (startsLine && mark.isWhitespace)
        }
        return out
    }
}

/// A text still arriving. Blocks that have ended are read once and stay as they are; only the last one is read again with each piece.
public struct MarkdownStream: Sendable {
    public private(set) var settled: [MarkdownBlock<String>] = []
    /// The block still growing; nil until there are words to show.
    public private(set) var live: MarkdownBlock<String>?
    private var unsettled = ""
    private var wrapper: MarkdownReader.Fence?

    public init() {}

    public mutating func append(_ piece: String) {
        unsettled += piece
        var reader = MarkdownReader(unsettled, isArriving: true, wrapper: wrapper)
        let found = reader.read()
        live = found.last?.block
        guard found.count > 1, let last = found.last else { return }
        settled += found.dropLast().map(\.block)
        unsettled = String(unsettled[last.start...])
        wrapper = last.wrapper
    }
}

/// Reads a text line by line. Foundation's own block parser joins lines, turns "Title" over "---" into a heading and has no
/// notion of a text still arriving, so only the inline marks are left to it.
private struct MarkdownReader {
    struct Found {
        let start: String.Index
        /// The markdown fence it was read inside of.
        let wrapper: Fence?
        let block: MarkdownBlock<String>
    }

    /// Quotes inside quotes past this many are left as typed, so a line of ">" can't exhaust the stack here or in a view.
    static let deepestQuote = 8

    private let source: String
    private let lines: [Substring]
    private let end: String.Index
    private let isArriving: Bool
    private let depth: Int
    /// A reply often comes whole inside a ```markdown fence: the fence is passed over and what it holds is read as blocks.
    private var wrapper: Fence?
    private var index = 0

    init(_ source: String, isArriving: Bool, wrapper: Fence? = nil, depth: Int = 0) {
        self.source = source
        self.isArriving = isArriving
        self.wrapper = wrapper
        self.depth = depth
        var lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var end = source.endIndex
        if isArriving, let last = lines.last, Self.isUndecided(last) {
            end = last.startIndex
            lines.removeLast()
        }
        self.lines = lines
        self.end = end
    }

    mutating func read() -> [Found] {
        var found: [Found] = []
        while index < lines.count {
            let line = lines[index]
            if Self.isBlank(line) {
                index += 1
            } else if let wrapper, wrapper.isClosed(by: line) {
                self.wrapper = nil
                index += 1
            } else if wrapper == nil, let fence = Self.fence(line), fence.holdsMarkdown {
                wrapper = fence
                index += 1
            } else {
                found.append(Found(start: line.startIndex, wrapper: wrapper, block: readBlock()))
            }
        }
        return found
    }

    private mutating func readBlock() -> MarkdownBlock<String> {
        let line = lines[index]
        if let fence = Self.fence(line) { return readCode(fence) }
        if let heading = Self.heading(line) {
            if Self.isParagraph(heading.words) { return readText(from: heading.words.startIndex) }
            index += 1
            return .heading(level: heading.level, words: String(heading.words))
        }
        if Self.isRule(line) {
            index += 1
            return .rule
        }
        if Self.item(line) != nil { return readList() }
        if quoted(line) != nil { return readQuote() }
        if startsTable(at: index) { return readTable() }
        return readText()
    }

    private func startsBlock(at index: Int) -> Bool {
        let line = lines[index]
        return Self.fence(line) != nil || Self.heading(line) != nil || Self.isRule(line)
            || Self.item(line) != nil || quoted(line) != nil || startsTable(at: index)
    }

    /// The last line of a text still arriving when it holds only marks and digits, which the next words may turn into
    /// a list, a table, a rule or plain text. It waits, so no block shows in one shape and changes to another.
    private static func isUndecided(_ line: Substring) -> Bool {
        fence(line) != nil || line.allSatisfy { $0.isWhitespace || $0.isNumber || "#>*+-_`~|:=.()[]xX".contains($0) }
    }

    // MARK: - Text

    private mutating func readText(from start: String.Index? = nil) -> MarkdownBlock<String> {
        let start = start ?? lines[index].startIndex
        index += 1
        while index < lines.count, !Self.isBlank(lines[index]), !startsBlock(at: index) { index += 1 }
        while index < lines.count, Self.isBlank(lines[index]) { index += 1 }
        return .text(String(source[start..<(index < lines.count ? lines[index].startIndex : end)]))
    }

    /// Summaries were once saved with the line breaks of a paragraph taken out, its heading run into its sentences.
    private static func isParagraph(_ heading: Substring) -> Bool {
        heading.count > 90 || (heading.last == "." && heading.split(whereSeparator: \.isWhitespace).count > 8)
    }

    private static func heading(_ line: Substring) -> (level: Int, words: Substring)? {
        guard indent(of: line) < 4 else { return nil }
        let body = line.drop(while: \.isWhitespace)
        let level = body.prefix { $0 == "#" }.count
        let rest = body.dropFirst(level)
        guard 1...6 ~= level, rest.first?.isWhitespace == true else { return nil }
        var words = trimmed(rest)
        let closing = words.reversed().prefix { $0 == "#" }.count
        if closing > 0, words.dropLast(closing).last?.isWhitespace == true { words = trimmed(words.dropLast(closing)) }
        return words.isEmpty ? nil : (level, words)
    }

    private static func isRule(_ line: Substring) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let mark = marks.first, "-*_".contains(mark) else { return false }
        return marks.allSatisfy { $0 == mark }
    }

    // MARK: - Lists

    private struct Item {
        let indent: Int
        let marker: MarkdownMarker
        let words: String
    }

    /// Up to three digits make a number: "2026. A year of…" is a sentence.
    private static func item(_ line: Substring) -> Item? {
        let body = line.drop(while: \.isWhitespace)
        guard let first = body.first, !isRule(line) else { return nil }
        var marker = MarkdownMarker.bullet
        var rest = body.dropFirst()
        if !"-*+".contains(first) {
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            rest = body.dropFirst(digits.count)
            guard 1...3 ~= digits.count, let number = Int(digits), let close = rest.first, close == "." || close == ")" else { return nil }
            marker = .number(number, close: close)
            rest = rest.dropFirst()
        }
        guard rest.first?.isWhitespace == true else { return nil }
        var words = trimmed(rest)
        // A numbered task keeps its number, and its box as typed.
        for (box, checked) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where marker == .bullet && words.hasPrefix(box) {
            marker = .box(checked: checked)
            words = trimmed(words.dropFirst(box.count))
        }
        return words.isEmpty ? nil : Item(indent: indent(of: line), marker: marker, words: String(words))
    }

    private mutating func readList() -> MarkdownBlock<String> {
        var items: [MarkdownListItem<String>] = []
        var indents: [Int] = []
        var numbers: [Int: (typed: MarkdownMarker, shown: Int)] = [:]
        while index < lines.count {
            var next = index
            while next < lines.count, Self.isBlank(lines[next]) { next += 1 }
            guard next < lines.count else { break }
            if let item = Self.item(lines[next]) {
                while let last = indents.last, item.indent < last { indents.removeLast() }
                if indents.last.map({ item.indent >= $0 + 2 }) ?? true { indents.append(item.indent) }
                let level = indents.count - 1
                numbers = numbers.filter { $0.key <= level }
                var marker = item.marker
                if case .number(let typed, let close) = marker {
                    // A list typed 1. 1. 1. counts up; any other keeps the numbers it was given.
                    let shown = numbers[level].map { $0.typed == item.marker ? $0.shown + 1 : typed } ?? typed
                    numbers[level] = (item.marker, shown)
                    marker = .number(shown, close: close)
                } else {
                    numbers[level] = nil
                }
                items.append(MarkdownListItem(marker: marker, level: level, words: item.words))
            } else if let last = indents.last, Self.indent(of: lines[next]) >= last + 2, !startsBlock(at: next) {
                items[items.count - 1].words += (next > index ? "\n\n" : "\n") + Self.trimmed(lines[next])
            } else {
                break
            }
            index = next + 1
        }
        return .list(items)
    }

    // MARK: - Quotes

    /// The line without its ">", which marks a quote before a space, another ">" or nothing: ">50% agreed" is a sentence.
    private func quoted(_ line: Substring) -> Substring? {
        let body = line.drop(while: \.isWhitespace)
        guard depth < Self.deepestQuote, body.first == ">" else { return nil }
        let rest = body.dropFirst()
        guard let next = rest.first, next != ">" else { return rest }
        return next.isWhitespace ? rest.dropFirst() : nil
    }

    private mutating func readQuote() -> MarkdownBlock<String> {
        var inner: [Substring] = []
        while index < lines.count, let words = quoted(lines[index]) {
            inner.append(words)
            index += 1
        }
        var reader = MarkdownReader(inner.joined(separator: "\n"), isArriving: isArriving && index == lines.count, depth: depth + 1)
        return .quote(reader.read().map(\.block))
    }

    // MARK: - Code

    struct Fence {
        let mark: Character
        let count: Int
        let indent: Int
        let info: String

        var holdsMarkdown: Bool { ["markdown", "md"].contains(info.lowercased()) }

        func isClosed(by line: Substring) -> Bool {
            let body = MarkdownReader.trimmed(line)
            return body.count >= count && body.allSatisfy { $0 == mark }
        }
    }

    private static func fence(_ line: Substring) -> Fence? {
        let body = line.drop(while: \.isWhitespace)
        guard let mark = body.first, mark == "`" || mark == "~" else { return nil }
        let count = body.prefix { $0 == mark }.count
        guard count >= 3, !body.dropFirst(count).contains(mark) else { return nil }
        return Fence(mark: mark, count: count, indent: indent(of: line), info: String(trimmed(body.dropFirst(count))))
    }

    private mutating func readCode(_ fence: Fence) -> MarkdownBlock<String> {
        // One word there names the language; more are code typed on the fence's own line.
        var code = fence.info.contains(where: \.isWhitespace) ? [fence.info[...]] : []
        index += 1
        while index < lines.count {
            let line = lines[index]
            index += 1
            if fence.isClosed(by: line) { break }
            let margin = line.prefix(fence.indent).prefix(while: \.isWhitespace).count
            code.append(line.dropFirst(margin))
        }
        return .code(code.joined(separator: "\n"))
    }

    // MARK: - Tables

    /// While the text arrives, a line that opens with a pipe is a table's header before the row of dashes proves it.
    private func startsTable(at index: Int) -> Bool {
        guard Self.isRow(lines[index]) else { return false }
        return index + 1 < lines.count ? Self.alignments(in: lines[index + 1]) != nil : isArriving
    }

    private static func isRow(_ line: Substring) -> Bool {
        line.first { !$0.isWhitespace } == "|"
    }

    private mutating func readTable() -> MarkdownBlock<String> {
        let header = Self.cells(in: lines[index])
        index += 1
        var alignments: [MarkdownAlignment] = []
        var rows: [[String]] = []
        if index < lines.count, let found = Self.alignments(in: lines[index]) {
            alignments = found
            index += 1
            while index < lines.count, Self.isRow(lines[index]) {
                rows.append(Self.cells(in: lines[index]))
                index += 1
            }
        }
        let columns = rows.map(\.count).reduce(header.count, max)
        func filled(_ cells: [String]) -> [String] { cells + Array(repeating: "", count: columns - cells.count) }
        return .table(MarkdownTable(
            alignments: (0..<columns).map { $0 < alignments.count ? alignments[$0] : .leading },
            header: filled(header),
            rows: rows.map(filled)
        ))
    }

    private static func alignments(in line: Substring) -> [MarkdownAlignment]? {
        guard isRow(line) else { return nil }
        var found: [MarkdownAlignment] = []
        for cell in cells(in: line) {
            guard cell.contains("-"), cell.wholeMatch(of: /:?-+:?/) != nil else { return nil }
            found.append(cell.hasSuffix(":") ? (cell.hasPrefix(":") ? .center : .trailing) : .leading)
        }
        return found
    }

    private static func cells(in line: Substring) -> [String] {
        var cells: [String] = []
        var cell = ""
        var isEscaped = false
        for character in trimmed(line).dropFirst() {
            if character == "|", !isEscaped {
                cells.append(cell)
                cell = ""
            } else {
                if character == "|" { cell.removeLast() }
                cell.append(character)
            }
            isEscaped = character == "\\" && !isEscaped
        }
        if !isBlank(cell[...]) || cells.isEmpty { cells.append(cell) }
        return cells.map { String(trimmed($0.replacing(/<br ?\/?>/, with: "\n")[...])) }
    }

    // MARK: - Lines

    private static func isBlank(_ line: Substring) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func indent(of line: Substring) -> Int {
        line.prefix(while: \.isWhitespace).reduce(0) { $1 == "\t" ? ($0 / 4 + 1) * 4 : $0 + 1 }
    }

    static func trimmed(_ text: Substring) -> Substring {
        let start = text.drop(while: \.isWhitespace)
        guard let last = start.lastIndex(where: { !$0.isWhitespace }) else { return start }
        return start[...last]
    }
}
