import Foundation
@preconcurrency import WhisperKit

/// Folds a phrase repeated back to back into one copy, across the segments of one decode:
/// "Point, good point, good point." reads "Point, good point."
enum RepetitionLoop {
    private struct Token {
        var segment: Int
        var text: String
        var word: Int?

        var key: String {
            let letters = text.lowercased().filter { $0.isLetter || $0.isNumber }
            return letters.isEmpty ? text.trimmingCharacters(in: .whitespaces) : letters
        }
    }

    static func collapsed(_ segments: [TranscriptionSegment]) -> [TranscriptionSegment] {
        let timed = !segments.isEmpty && segments.allSatisfy { !($0.words ?? []).isEmpty }
        let tokens = segments.enumerated().flatMap { index, segment -> [Token] in
            if timed, let words = segment.words {
                return words.enumerated().map { Token(segment: index, text: $1.word, word: $0) }
            }
            return segment.text.split(whereSeparator: \.isWhitespace).map { Token(segment: index, text: String($0)) }
        }
        var folded = tokens
        while true {
            let next = foldedOnce(folded)
            guard next.count < folded.count else { break }
            folded = next
        }
        guard folded.count < tokens.count else { return segments }
        return segments.indices.compactMap { index in
            let kept = folded.filter { $0.segment == index }
            return kept.isEmpty ? nil : rebuilt(segments[index], from: kept, timed: timed)
        }
    }

    private static func rebuilt(_ segment: TranscriptionSegment, from kept: [Token], timed: Bool) -> TranscriptionSegment {
        var rebuilt = segment
        guard timed, let words = segment.words else {
            rebuilt.text = kept.map(\.text).joined(separator: " ")
            rebuilt.words = nil
            return rebuilt
        }
        rebuilt.text = kept.map(\.text).joined()
        rebuilt.words = kept.compactMap { token in
            token.word.map { index in
                var word = words[index]
                word.word = token.text
                return word
            }
        }
        return rebuilt
    }

    /// The kept copy ends on the last copy's final word, so the phrase keeps the punctuation the loop closed on.
    private static func foldedOnce(_ tokens: [Token]) -> [Token] {
        var out: [Token] = []
        var start = 0
        while start < tokens.count {
            guard let (length, copies) = repeatedRun(at: start, in: tokens),
                  !runReaches(past: start + copies * length, from: start + 1, in: tokens) else {
                out.append(tokens[start])
                start += 1
                continue
            }
            var phrase = Array(tokens[start..<start + length])
            let closing = tokens[start + copies * length - 1].text
            phrase[length - 1].text = closing
            out += phrase
            start += copies * length
        }
        return out
    }

    /// A run one token later that ends further in is the loop proper, so the phrase is cut from its first copy.
    private static func runReaches(past end: Int, from start: Int, in tokens: [Token]) -> Bool {
        guard let (length, copies) = repeatedRun(at: start, in: tokens) else { return false }
        return start + copies * length > end
    }

    /// The shortest phrase at `start` that comes again straight after it, and how many copies run back to back.
    private static func repeatedRun(at start: Int, in tokens: [Token]) -> (length: Int, copies: Int)? {
        let remaining = tokens.count - start
        guard remaining >= 2 else { return nil }
        for length in 1...(remaining / 2) {
            var copies = 1
            while start + (copies + 1) * length <= tokens.count,
                  (0..<length).allSatisfy({ tokens[start + $0].key == tokens[start + copies * length + $0].key }) {
                copies += 1
            }
            if copies > 1 { return (length, copies) }
        }
        return nil
    }
}
