import Foundation

/// Pure split, merge and delete transforms over a segment list. Returns nil when the request is a no-op,
/// so callers can skip the undo registration entirely.
public enum SegmentSurgery {

    /// The new list, and how what hung off the old ids moves with it.
    public typealias Edit = (segments: [TranscriptSegment], remap: SegmentRemap)

    /// The split list, the two ids it minted and the remap of what the old id carried.
    public typealias Split = (segments: [TranscriptSegment], firstID: Int, secondID: Int, remap: SegmentRemap)

    public static func split(segments: [TranscriptSegment], id: TranscriptSegment.ID, atWordIndex index: Int) -> Split? {
        guard let position = segments.firstIndex(where: { $0.id == id }) else { return nil }
        let segment = segments[position]
        guard let words = segment.words, (1..<words.count).contains(index) else { return nil }
        // Fresh ids instead of renumbering: stale ids elsewhere (playback cache, find matches) degrade to a lookup miss, not a wrong hit.
        let firstID = nextID(after: segments)
        let secondID = firstID + 1
        let boundary = words[index].start
        let first = TranscriptSegment(
            id: firstID,
            start: segment.start,
            end: boundary,
            text: text(ofWordsAt: Array(0..<index), in: segment),
            speaker: segment.speaker,
            words: reindex(Array(words[..<index]), segmentID: firstID),
            paragraphBreak: segment.paragraphBreak
        )
        let second = TranscriptSegment(
            id: secondID,
            start: boundary,
            end: segment.end,
            text: text(ofWordsAt: Array(index..<words.count), in: segment),
            speaker: segment.speaker,
            words: reindex(Array(words[index...]), segmentID: secondID)
        )
        guard !first.text.isEmpty, !second.text.isEmpty else { return nil }
        var out = segments
        out.replaceSubrange(position...position, with: [first, second])
        return (out, firstID, secondID, .split(id: id, firstID: firstID))
    }

    public static func split(segments: [TranscriptSegment], id: TranscriptSegment.ID, atFraction fraction: Double) -> Split? {
        guard let position = segments.firstIndex(where: { $0.id == id }) else { return nil }
        let segment = segments[position]
        if let words = segment.words, words.count >= 2 {
            return split(segments: segments, id: id, atWordIndex: wordBoundary(nearest: fraction, in: words, segment: segment))
        }
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let offset = splitOffset(in: text, nearestTo: fraction) else { return nil }
        let head = String(text.prefix(offset)).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(text.dropFirst(offset)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        let boundary = segment.start + segment.duration * (Double(offset) / Double(text.count))
        let firstID = nextID(after: segments)
        let secondID = firstID + 1
        var out = segments
        out.replaceSubrange(position...position, with: [
            TranscriptSegment(
                id: firstID, start: segment.start, end: boundary, text: head, speaker: segment.speaker,
                paragraphBreak: segment.paragraphBreak
            ),
            TranscriptSegment(id: secondID, start: boundary, end: segment.end, text: tail, speaker: segment.speaker),
        ])
        return (out, firstID, secondID, .split(id: id, firstID: firstID))
    }

    public static func mergeWithNext(segments: [TranscriptSegment], id: TranscriptSegment.ID) -> Edit? {
        guard let position = segments.firstIndex(where: { $0.id == id }), position + 1 < segments.count else { return nil }
        let first = segments[position]
        let second = segments[position + 1]
        var merged = first
        merged.end = second.end
        merged.text = joined(first.text, second.text)
        if let firstWords = first.words, let secondWords = second.words {
            merged.words = reindex(firstWords + secondWords, segmentID: first.id)
        } else {
            merged.words = nil
        }
        var out = segments
        out.replaceSubrange(position...(position + 1), with: [merged])
        return (out, .merge(id: id, nextID: second.id))
    }

    private static func joined(_ first: String, _ second: String) -> String {
        let first = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let second = second.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty, !second.isEmpty else { return first + second }
        let spaceless = CohereWindows.isSpaceless(first, language: nil) && CohereWindows.isSpaceless(second, language: nil)
        return first + (spaceless ? "" : " ") + second
    }

    /// A deleted segment's paragraph break passes to the segment after it, unless that one has its own.
    public static func delete(segments: [TranscriptSegment], id: TranscriptSegment.ID) -> Edit? {
        guard let position = segments.firstIndex(where: { $0.id == id }) else { return nil }
        var out = segments
        let removed = out.remove(at: position)
        if position < out.count, out[position].paragraphBreak == nil {
            out[position].paragraphBreak = removed.paragraphBreak
        }
        return (out, .delete(id: id))
    }

    private static func nextID(after segments: [TranscriptSegment]) -> Int {
        (segments.map(\.id).max() ?? -1) + 1
    }

    private static func wordBoundary(nearest fraction: Double, in words: [WordTiming], segment: TranscriptSegment) -> Int {
        let target = segment.start + segment.duration * fraction
        return (1..<words.count).min { abs(words[$0].start - target) < abs(words[$1].start - target) } ?? 1
    }

    private static func splitOffset(in text: String, nearestTo fraction: Double) -> Int? {
        let target = fraction * Double(text.count)
        var best: Int?
        for (offset, character) in text.enumerated() where character.isWhitespace {
            if best == nil || abs(Double(offset) - target) < abs(Double(best!) - target) {
                best = offset
            }
        }
        return best
    }

    /// The words at `kept` as the line writes them, since Japanese and Chinese put no space between words; joined with spaces when the line doesn't hold them all in order.
    static func text(ofWordsAt kept: [Int], in segment: TranscriptSegment) -> String {
        let words = (segment.words ?? []).map(\.word)
        let line = segment.text
        guard let places = Self.places(of: words, in: line) else { return joinWords(kept.map { words[$0] }) }
        var text = ""
        var previous: Int?
        for index in kept {
            if let previous, index > previous + 1, text.last?.isWhitespace == false,
               line[places[previous].upperBound..<places[index].lowerBound].contains(where: \.isWhitespace) {
                text += " "
            }
            let start = index == 0 ? line.startIndex : places[index].lowerBound
            let end = index + 1 < places.count ? places[index + 1].lowerBound : line.endIndex
            text += line[start..<end]
            previous = index
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func places(of words: [String], in line: String) -> [Range<String.Index>]? {
        var places: [Range<String.Index>] = []
        var cursor = line.startIndex
        for word in words {
            let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let place = word.isEmpty ? cursor..<cursor : line.range(of: word, range: cursor..<line.endIndex) else { return nil }
            places.append(place)
            cursor = place.upperBound
        }
        return places
    }

    static func joinWords(_ tokens: [String]) -> String {
        DiarizationService.joinWordTexts(tokens).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func reindex(_ words: [WordTiming], segmentID: Int) -> [WordTiming] {
        words.enumerated().map { index, word in
            var word = word
            word.id = "\(segmentID)-\(index)"
            return word
        }
    }
}
