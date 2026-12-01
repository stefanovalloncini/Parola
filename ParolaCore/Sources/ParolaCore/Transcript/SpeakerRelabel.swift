import Foundation

public extension Transcript {
    /// Each segment takes the speaker of the segment in `labelled` that has its id. Text, timings and ids stay; a segment `labelled` lacks keeps its speaker.
    func takingSpeakers(from labelled: Transcript) -> Transcript {
        let speakers = Dictionary(labelled.segments.map { ($0.id, $0.speaker) }, uniquingKeysWith: { first, _ in first })
        var out = self
        out.speakersSkipped = nil
        out.speakerModelName = labelled.speakerModelName
        out.segments = segments.map { segment in
            guard let speaker = speakers[segment.id] else { return segment }
            var relabelled = segment
            relabelled.speaker = speaker
            relabelled.words = segment.words?.map { word in
                var word = word
                word.speaker = speaker
                return word
            }
            return relabelled
        }
        return out
    }
}
