import Foundation

/// Splits segments longer than a number of characters, so the transcript and its subtitles get shorter lines.
/// A segment breaks at the sentence end nearest its middle, else at its longest pause between timed words,
/// else after a comma, else between the words nearest its middle, and each piece breaks again until it fits.
/// A piece with no space left in it stays whole.
public enum SegmentLengthLimit {
    static let pauseSeconds = 0.4

    public static func split(_ segments: [TranscriptSegment], maximum: Int) -> [TranscriptSegment] {
        guard maximum > 0 else { return segments }
        return segments.flatMap { pieces(of: $0, maximum: maximum) }
    }

    private struct Line {
        let tokens: [String]
        let words: [WordTiming]?
        let maximum: Int

        var timed: [WordTiming]? { words?.count == tokens.count ? words : nil }

        func length(_ range: Range<Int>) -> Int {
            tokens[range].reduce(0) { $0 + $1.count } + max(range.count - 1, 0)
        }

        /// A comma counts only when neither side is left a scrap.
        func rank(of boundary: Int, in range: Range<Int>) -> Int {
            let before = tokens[boundary - 1]
            if endsSentence(before) { return 3 }
            if let timed, timed[boundary].start - timed[boundary - 1].end >= SegmentLengthLimit.pauseSeconds { return 2 }
            if let last = before.last, ",;:".contains(last),
               min(length(range.lowerBound..<boundary), length(boundary..<range.upperBound)) >= maximum / 4 {
                return 1
            }
            return 0
        }

        private func endsSentence(_ token: String) -> Bool {
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'»”’)]}"))
            guard let last = trimmed.last else { return false }
            return ".!?…。！？".contains(last)
        }
    }

    private static func pieces(of segment: TranscriptSegment, maximum: Int) -> [TranscriptSegment] {
        let tokens = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let line = Line(tokens: tokens, words: segment.words, maximum: maximum)
        guard tokens.count > 1, line.length(0..<tokens.count) > maximum else { return [segment] }
        let ranges = cut(0..<tokens.count, in: line)
        guard ranges.count > 1 else { return [segment] }
        let starts = ranges.indices.map { index in
            index == 0 ? segment.start : boundaryTime(before: ranges[index].lowerBound, of: segment, in: line)
        }
        return ranges.enumerated().map { index, range in
            var piece = segment
            piece.start = starts[index]
            piece.end = index + 1 < ranges.count ? starts[index + 1] : segment.end
            piece.text = tokens[range].joined(separator: " ")
            piece.words = words(of: segment, in: line, range: range, piece: index, starts: starts)
            return piece
        }
    }

    private static func cut(_ range: Range<Int>, in line: Line) -> [Range<Int>] {
        guard range.count > 1, line.length(range) > line.maximum else { return [range] }
        let middle = Double(line.length(range)) / 2
        func offset(_ boundary: Int) -> Double { abs(Double(line.length(range.lowerBound..<boundary)) - middle) }
        let best = ((range.lowerBound + 1)..<range.upperBound).max { a, b in
            let rankA = line.rank(of: a, in: range), rankB = line.rank(of: b, in: range)
            return rankA != rankB ? rankA < rankB : offset(a) > offset(b)
        }
        guard let best else { return [range] }
        return cut(range.lowerBound..<best, in: line) + cut(best..<range.upperBound, in: line)
    }

    private static func boundaryTime(before token: Int, of segment: TranscriptSegment, in line: Line) -> Double {
        if let timed = line.timed { return min(max(timed[token].start, segment.start), segment.end) }
        let share = Double(line.length(0..<token) + 1) / Double(line.length(0..<line.tokens.count))
        return segment.start + segment.duration * share
    }

    private static func words(
        of segment: TranscriptSegment, in line: Line, range: Range<Int>, piece: Int, starts: [Double]
    ) -> [WordTiming]? {
        guard let words = segment.words else { return nil }
        if line.timed != nil { return Array(words[range]) }
        let kept = words.filter { word in (starts.lastIndex { $0 <= word.start } ?? 0) == piece }
        return kept.isEmpty ? nil : kept
    }
}
