import Foundation

/// Groups a transcript's segments into the paragraphs the Paragraphs view shows: a new paragraph opens on a speaker
/// change, at a chapter, after a pause, on the one-voice length rule and at the segment cap. A segment's
/// `paragraphBreak` forces or suppresses the pause and one-voice breaks; speaker turns, chapters and the hard cap
/// always open one.
public enum TranscriptParagraphBuilder {
    public static let softSegmentCap = 40
    public static let hardSegmentCap = 48

    public struct Options: Sendable, Equatable {
        public var showsSpeakers: Bool
        public var chapterOpenings: Set<TranscriptSegment.ID>
        public var softCap: Int
        public var hardCap: Int
        public var pause: Double

        public init(
            showsSpeakers: Bool,
            chapterOpenings: Set<TranscriptSegment.ID> = [],
            softCap: Int = TranscriptParagraphBuilder.softSegmentCap,
            hardCap: Int = TranscriptParagraphBuilder.hardSegmentCap,
            pause: Double = TranscriptParagraphRule.pauseSeconds
        ) {
            self.showsSpeakers = showsSpeakers
            self.chapterOpenings = chapterOpenings
            self.softCap = softCap
            self.hardCap = hardCap
            self.pause = pause
        }

        /// Speaker names show once two or more speak.
        public init(segments: [TranscriptSegment]) {
            let labels = Set(segments.lazy.filter(TranscriptParagraphBuilder.hasText).compactMap {
                TranscriptParagraphRule.speakerLabel(for: $0.speaker)
            })
            self.init(showsSpeakers: labels.count >= 2)
        }
    }

    /// Why a paragraph opens. A `pause` paragraph stays in the same block as the one before it; the others start a new block.
    public enum Opening: Sendable, Equatable {
        case turn
        case chapter
        case voice
        case cap
        case pause
    }

    public struct Paragraph: Sendable, Equatable {
        /// Nil only for the first paragraph when nothing opened it.
        public var opening: Opening?
        public var segmentIDs: [TranscriptSegment.ID]

        public init(opening: Opening?, segmentIDs: [TranscriptSegment.ID]) {
            self.opening = opening
            self.segmentIDs = segmentIDs
        }
    }

    /// Segments with no text belong to no paragraph.
    public static func paragraphs(segments: [TranscriptSegment], options: Options) -> [Paragraph] {
        var walker = Walker(options: options)
        var out: [Paragraph] = []
        for segment in segments where hasText(segment) {
            let opening = walker.next(segment)
            if out.isEmpty || opening != nil {
                out.append(Paragraph(opening: opening, segmentIDs: [segment.id]))
            } else {
                out[out.count - 1].segmentIDs.append(segment.id)
            }
        }
        return out
    }

    /// Steps through the segments in order and says which ones open a paragraph.
    public struct Walker: Sendable, Equatable {
        private let options: Options
        private var voice: TranscriptParagraphRule.SingleVoiceParagraphs
        private var lastEnd: Double?
        private var shownSpeaker: String?
        private var segmentCount = 0
        private var lastEndedSentence = false

        public init(options: Options) {
            self.options = options
            self.voice = TranscriptParagraphRule.SingleVoiceParagraphs(pause: options.pause)
        }

        /// The opening this segment makes, or nil when it continues the paragraph. A segment with no text is skipped.
        public mutating func next(_ segment: TranscriptSegment) -> Opening? {
            next(segment, paragraphBreak: segment.paragraphBreak)
        }

        mutating func next(_ segment: TranscriptSegment, paragraphBreak: Bool?) -> Opening? {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let derivedPause = TranscriptParagraphRule.breaksParagraph(after: lastEnd, start: segment.start, pause: options.pause)
            let pauseBreak = lastEnd != nil && (paragraphBreak ?? derivedPause)
            lastEnd = segment.end
            let opensVoice = !options.showsSpeakers && voice.opens(segment, paragraphBreak: paragraphBreak)
            let opening: Opening?
            if options.showsSpeakers, let label = TranscriptParagraphRule.speakerLabel(for: segment.speaker), label != shownSpeaker {
                shownSpeaker = label
                opening = .turn
            } else if options.chapterOpenings.contains(segment.id) {
                opening = .chapter
            } else if opensVoice {
                opening = .voice
            } else if segmentCount >= options.hardCap
                        || (paragraphBreak != false && segmentCount >= options.softCap && (lastEndedSentence || pauseBreak)) {
                opening = .cap
            } else if pauseBreak, segmentCount > 0 {
                opening = .pause
            } else {
                opening = nil
            }
            if let opening, opening != .pause { segmentCount = 0 }
            segmentCount += 1
            lastEndedSentence = TranscriptParagraphRule.endsSentence(body)
            return opening
        }
    }

    static func hasText(_ segment: TranscriptSegment) -> Bool {
        !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
