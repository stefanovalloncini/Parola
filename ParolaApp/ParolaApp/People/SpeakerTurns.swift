import ParolaCore

/// One speaker's turns in a transcript, cut where the page puts a heading: at a change of speaker and at a chapter.
struct SpeakerTurns {
    private struct Turn {
        var shown: Set<TranscriptSegment.ID> = []
        var named: Set<TranscriptSegment.ID> = []
        var isSpoken = false
    }

    private let turns: [Turn]

    init(of label: String, in segments: [TranscriptSegment], chapters: [Chapter]) {
        let openings = ChapterPlacement.openings(chapters: chapters, segments: segments)
        var walker = TranscriptParagraphBuilder.Walker(options: .init(showsSpeakers: true, chapterOpenings: Set(openings.keys)))
        let label = TranscriptParagraphRule.speakerLabel(for: label)
        var turns = [Turn()]
        for segment in segments {
            let opening = walker.next(segment)
            if opening == .turn || opening == .chapter { turns.append(Turn()) }
            turns[turns.count - 1].shown.insert(segment.id)
            guard let label, TranscriptParagraphRule.speakerLabel(for: segment.speaker) == label else { continue }
            turns[turns.count - 1].named.insert(segment.id)
            if !segment.text.allSatisfy(\.isWhitespace) { turns[turns.count - 1].isSpoken = true }
        }
        self.turns = turns.filter(\.isSpoken)
    }

    var count: Int { turns.count }

    /// The lines the speaker says in the turn that shows `line`; empty when that turn is someone else's.
    func lines(at line: TranscriptSegment.ID) -> Set<TranscriptSegment.ID> {
        turns.first { $0.shown.contains(line) }?.named ?? []
    }
}
