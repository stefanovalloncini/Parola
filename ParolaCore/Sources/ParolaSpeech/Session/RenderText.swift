import Foundation
import ParolaCore

/// A unit's text as a renderer gets it: spelled out if needed, trimmed, cut to `maxUnitChars`; none means silence.
enum RenderText {
    private static let clauseMarks: Set<Character> = [",", ";", ":"]
    private static let fullWidthMarks: Set<Character> = ["、", "，", "；", "：", "。"]
    private static let endMarks: Set<Character> = [".", "!", "?", ";", ":", ",", "'", "\"", "…", ")", "]", "}"]

    static func pieces(of text: String, language: String, capabilities: SpeechRendererCapabilities) -> [String] {
        let spoken = capabilities.expandsNumbers
            ? SpokenTextNormalizer.strippingNonSpeechText(text)
            : SpokenTextNormalizer.normalize(text, language: language)
        return split(spoken, maxLength: capabilities.maxUnitChars(for: language)).filter(isSpoken)
    }

    /// Cuts near every k-th of a text that needs k pieces; a piece cut at a space ends with a comma, so a closing full stop never comes.
    static func split(_ text: String, maxLength: Int) -> [String] {
        let limit = max(1, maxLength)
        var pieces: [String] = []
        var rest = Array(text)[...]
        while true {
            while let first = rest.first, first.isWhitespace { rest = rest.dropFirst() }
            guard !rest.isEmpty else { break }
            guard rest.count > limit else {
                pieces.append(trimmingTrailingWhitespace(rest))
                break
            }
            let (length, atSpace) = cut(in: rest, limit: limit)
            var piece = trimmingTrailingWhitespace(rest.prefix(length))
            if atSpace, let last = piece.last, !endMarks.contains(last) { piece.append(",") }
            if !piece.isEmpty { pieces.append(piece) }
            rest = rest.dropFirst(length)
        }
        return pieces
    }

    /// The next piece's length and whether it stops at a space: a clause mark near the even share, else the nearest space, else a hard cut.
    private static func cut(in text: ArraySlice<Character>, limit: Int) -> (length: Int, atSpace: Bool) {
        let count = text.count
        let usable = max(1, limit - 1)
        let pieceCount = (count + usable - 1) / usable
        let share = (count + pieceCount - 1) / pieceCount
        let floor = max(1, count - (pieceCount - 1) * usable)
        let reach = max(4, share / 4)
        let start = text.startIndex
        var clause: Int?
        var space: Int?
        var lastSpace: Int?
        for length in 1...limit {
            let index = start + length - 1
            let character = text[index]
            let next = index + 1
            if fullWidthMarks.contains(character) || (clauseMarks.contains(character) && (next == text.endIndex || text[next].isWhitespace)) {
                if length >= floor, abs(length - share) <= reach, clause.map({ abs(length - share) < abs($0 - share) }) ?? true {
                    clause = length
                }
            }
            guard length < limit, next < text.endIndex, text[next].isWhitespace else { continue }
            lastSpace = length
            if length >= floor, space.map({ abs(length - share) < abs($0 - share) }) ?? true { space = length }
        }
        if let clause { return (clause, false) }
        if let space { return (space, true) }
        if let lastSpace { return (lastSpace, true) }
        return (limit, false)
    }

    private static func trimmingTrailingWhitespace(_ text: ArraySlice<Character>) -> String {
        var end = text.endIndex
        while end > text.startIndex, text[end - 1].isWhitespace { end -= 1 }
        return String(text[text.startIndex..<end])
    }

    private static func isSpoken(_ piece: String) -> Bool {
        piece.contains { $0.isLetter || $0.isNumber }
    }
}
