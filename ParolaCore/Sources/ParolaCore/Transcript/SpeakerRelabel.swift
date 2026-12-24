import Foundation

public extension Transcript {
    /// Takes the speakers `labelled` found for the same lines, and its cuts where two people share a line: the first part keeps the line's
    /// id, the others get new ones. A line edited since `labelled` was made stays whole, under whoever says most of it; one `labelled`
    /// lacks keeps its speaker.
    func takingSpeakers(from labelled: Transcript) -> Transcript {
        let ids = Set(segments.map(\.id))
        var parts: [TranscriptSegment.ID: [TranscriptSegment]] = [:]
        var line: TranscriptSegment.ID?
        for segment in labelled.segments {
            if ids.contains(segment.id) { line = segment.id }
            if let line { parts[line, default: []].append(segment) }
        }
        var nextID = (ids.max() ?? -1) + 1
        var out = self
        out.speakersSkipped = nil
        out.speakerModelName = labelled.speakerModelName
        out.segments = segments.flatMap { segment -> [TranscriptSegment] in
            guard let parts = parts[segment.id] else { return [segment] }
            guard parts.count > 1, segment.reads(as: parts) else { return [segment.said(by: parts.mainSpeaker)] }
            return parts.enumerated().map { index, part in
                var part = part
                part.paragraphBreak = index == 0 ? segment.paragraphBreak : nil
                guard index > 0 else { return part }
                part.id = nextID
                part.words = part.words.map { SegmentSurgery.reindex($0, segmentID: nextID) }
                nextID += 1
                return part
            }
        }
        return out
    }
}

private extension TranscriptSegment {
    func said(by speaker: String?) -> TranscriptSegment {
        var said = self
        said.speaker = speaker
        said.words = words?.map { word in
            var word = word
            word.speaker = speaker
            return word
        }
        return said
    }

    func reads(as parts: [TranscriptSegment]) -> Bool {
        text.filter { !$0.isWhitespace } == parts.map(\.text).joined().filter { !$0.isWhitespace }
    }
}

private extension [TranscriptSegment] {
    var mainSpeaker: String? {
        var seconds: [String?: Double] = [:]
        for part in self { seconds[part.speaker, default: 0] += part.duration }
        let longest = seconds.values.max()
        return first { seconds[$0.speaker] == longest }?.speaker ?? nil
    }
}
