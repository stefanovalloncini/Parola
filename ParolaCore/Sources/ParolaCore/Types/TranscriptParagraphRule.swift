import Foundation

/// The paragraph and speaker-turn rule shared by the transcript pane's render, its Copy button, and the reading-script builder.
public enum TranscriptParagraphRule {
    public static let pauseSeconds: Double = 1.5

    /// A one-voice transcript has no turns, so a paragraph also ends once it runs this long or holds this many sentences.
    public static let singleVoiceSeconds: Double = 45
    public static let singleVoiceSentences = 6

    /// Says which segments of a one-voice transcript open a paragraph: the first, one after a pause, and one after a sentence once the paragraph is long enough.
    public struct SingleVoiceParagraphs: Sendable, Equatable {
        private let pause: Double
        private var lastEnd: Double?
        private var openedAt: Double?
        private var sentences = 0
        private var lastEndedSentence = false

        public init(pause: Double = TranscriptParagraphRule.pauseSeconds) {
            self.pause = pause
        }

        public mutating func opens(_ segment: TranscriptSegment) -> Bool {
            opens(segment, paragraphBreak: segment.paragraphBreak)
        }

        mutating func opens(_ segment: TranscriptSegment, paragraphBreak: Bool?) -> Bool {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return false }
            let long = lastEndedSentence
                && ((openedAt.map { segment.start - $0 >= TranscriptParagraphRule.singleVoiceSeconds } ?? false)
                    || sentences >= TranscriptParagraphRule.singleVoiceSentences)
            let derived = long || TranscriptParagraphRule.breaksParagraph(after: lastEnd, start: segment.start, pause: pause)
            let opens = openedAt == nil || (paragraphBreak ?? derived)
            if opens {
                openedAt = segment.start
                sentences = 0
            }
            sentences += TranscriptParagraphRule.sentenceCount(in: body)
            lastEnd = segment.end
            lastEndedSentence = TranscriptParagraphRule.endsSentence(body)
            return opens
        }
    }

    public static func endsSentence(_ body: String) -> Bool {
        guard let terminal = body.last(where: { !closingMarks.contains($0) }) else { return false }
        return terminators.contains(terminal)
    }

    static func sentenceCount(in body: String) -> Int {
        let characters = Array(body)
        var count = 0
        for (index, character) in characters.enumerated() where terminators.contains(character) {
            guard index + 1 < characters.count else {
                count += 1
                continue
            }
            let next = characters[index + 1]
            if next.isWhitespace || closingMarks.contains(next) { count += 1 }
        }
        return count
    }

    private static let terminators = Set(".!?…。！？")
    private static let closingMarks = Set("\"')]»”’")

    public static func breaksParagraph(
        after previousEnd: Double?,
        start: Double,
        pause: Double = pauseSeconds
    ) -> Bool {
        guard let previousEnd else { return false }
        return start - previousEnd >= pause
    }

    /// Paragraphs separated by a blank line, speaker runs opened by their label: what a select-all of the transcript pane copies.
    public static func plainText(
        segments: [TranscriptSegment],
        includeSpeakerLabels: Bool,
        pause: Double = pauseSeconds
    ) -> String {
        var out = ""
        var shownSpeaker: String?
        var lastEnd: Double?
        var lastBody = ""
        var voice = SingleVoiceParagraphs(pause: pause)

        for seg in segments {
            let body = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let pauseBreak = includeSpeakerLabels
                ? lastEnd != nil && (seg.paragraphBreak ?? breaksParagraph(after: lastEnd, start: seg.start, pause: pause))
                : voice.opens(seg)
            lastEnd = seg.end
            let label = includeSpeakerLabels ? speakerLabel(for: seg.speaker) : nil
            if let label, label != shownSpeaker {
                if !out.isEmpty { out += "\n\n" }
                out += label + "\n"
                shownSpeaker = label
            } else if pauseBreak, !out.isEmpty {
                out += "\n\n"
            } else {
                out += ScriptSpacing.separator(between: lastBody, and: body)
            }
            out += body
            lastBody = body
        }
        return out
    }

    /// Copy Transcript's text, which every way of handing the transcript out shares: speaker names once two or more speak.
    public static func plainText(of transcript: Transcript) -> String {
        plainText(segments: transcript.segments, includeSpeakerLabels: transcript.uniqueSpeakers.count >= 2)
    }

    public static func speakerLabel(for speaker: String?) -> String? {
        guard let speaker else { return nil }
        let flattened = speaker
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flattened.isEmpty ? nil : flattened
    }
}
