import Foundation

/// Carries a segment's word timings over a change to its text. Words that stay keep their time and probability;
/// a changed run shares out the span of the words it replaced by length, a pure insertion shares a neighbour's span,
/// and when the stored words never matched the old text the whole segment's span is shared out. Every word whose
/// time was shared out is marked `estimated`.
public enum WordRealign {
    /// The words for `newText`, or nil when there were no words to carry or the new text has none.
    public static func realign(words: [WordTiming]?, oldText: String, newText: String, segment: TranscriptSegment) -> [WordTiming]? {
        guard let words, !words.isEmpty else { return nil }
        let newTokens = tokens(of: newText)
        guard !newTokens.isEmpty else { return nil }
        let carried = carried(words, from: oldText, to: newTokens) ?? spreadOverSegment(newTokens, words: words, segment: segment)
        return numbered(carried, segmentID: segment.id)
    }

    /// The words of `text` with `start`…`end` shared out among them by length, each marked estimated.
    static func sharedOut(_ text: String, from start: Double, to end: Double, segmentID: Int) -> [WordTiming]? {
        let spoken = tokens(of: text)
        guard !spoken.isEmpty else { return nil }
        return numbered(spread(spoken, from: start, to: max(end, start), probability: 1, speaker: nil), segmentID: segmentID)
    }

    /// Nil when `words` never matched `oldText` word for word, so a caller can tell a mismatch from a change.
    static func carried(_ words: [WordTiming], from oldText: String, to newText: String, segmentID: Int) -> [WordTiming]? {
        carried(words, from: oldText, to: tokens(of: newText)).map { numbered($0, segmentID: segmentID) }
    }

    private static func carried(_ words: [WordTiming], from oldText: String, to newTokens: [String]) -> [WordTiming]? {
        let oldTokens = tokens(of: oldText)
        guard words.map({ $0.word.trimmingCharacters(in: .whitespacesAndNewlines) }) == oldTokens else { return nil }
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in newTokens.difference(from: oldTokens) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [WordTiming] = []
        var i = 0
        var j = 0
        while i < words.count || j < newTokens.count {
            if i < words.count, j < newTokens.count, !removed.contains(i), !inserted.contains(j) {
                var kept = words[i]
                kept.word = newTokens[j]
                result.append(kept)
                i += 1
                j += 1
                continue
            }
            var span: [WordTiming] = []
            var spoken: [String] = []
            while i < words.count, removed.contains(i) {
                span.append(words[i])
                i += 1
            }
            while j < newTokens.count, inserted.contains(j) {
                spoken.append(newTokens[j])
                j += 1
            }
            if span.isEmpty, spoken.isEmpty { return nil }
            guard !spoken.isEmpty else { continue }
            if span.isEmpty {
                if i < words.count, j < newTokens.count {
                    span.append(words[i])
                    spoken.append(newTokens[j])
                    i += 1
                    j += 1
                } else if let previous = result.popLast() {
                    span.append(previous)
                    spoken.insert(previous.word, at: 0)
                } else {
                    return nil
                }
            }
            result.append(contentsOf: spread(spoken, from: span[0].start, to: span[span.count - 1].end, like: span))
        }
        return result
    }

    private static func spreadOverSegment(_ spoken: [String], words: [WordTiming], segment: TranscriptSegment) -> [WordTiming] {
        spread(spoken, from: segment.start, to: max(segment.end, segment.start), like: words)
    }

    private static func tokens(of text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func spread(_ spoken: [String], from start: Double, to end: Double, like span: [WordTiming]) -> [WordTiming] {
        spread(spoken, from: start, to: end, probability: span.map(\.probability).min() ?? 0, speaker: span.first?.speaker)
    }

    private static func spread(_ spoken: [String], from start: Double, to end: Double, probability: Double, speaker: String?) -> [WordTiming] {
        let total = Double(spoken.reduce(0) { $0 + $1.count })
        let length = end - start
        var cursor = start
        return spoken.enumerated().map { index, text in
            let wordEnd = index == spoken.count - 1 ? end : cursor + length * Double(text.count) / max(total, 1)
            defer { cursor = wordEnd }
            return WordTiming(id: "", word: text, start: cursor, end: wordEnd, probability: probability, speaker: speaker, estimated: true)
        }
    }

    private static func numbered(_ words: [WordTiming], segmentID: Int) -> [WordTiming] {
        words.enumerated().map { index, word in
            var numbered = word
            numbered.id = "\(segmentID)-\(index)"
            return numbered
        }
    }
}

extension TranscriptSegment {
    /// Sets the text and carries the word timings over to it with `WordRealign`.
    public mutating func retext(_ newText: String) {
        words = WordRealign.realign(words: words, oldText: text, newText: newText, segment: self)
        text = newText
    }
}
