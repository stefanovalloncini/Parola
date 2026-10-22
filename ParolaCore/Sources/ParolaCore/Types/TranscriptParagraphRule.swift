import Foundation

/// The paragraph and speaker-turn rule shared by the transcript pane's render, its Copy button, and the reading-script builder.
public enum TranscriptParagraphRule {
    public static let pauseSeconds: Double = 1.5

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

        for seg in segments {
            let body = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let pauseBreak = breaksParagraph(after: lastEnd, start: seg.start, pause: pause)
            lastEnd = seg.end
            let label = includeSpeakerLabels ? speakerLabel(for: seg.speaker) : nil
            if let label, label != shownSpeaker {
                if !out.isEmpty { out += "\n\n" }
                out += label + "\n"
                shownSpeaker = label
            } else if pauseBreak, !out.isEmpty {
                out += "\n\n"
            } else if !out.isEmpty {
                out += " "
            }
            out += body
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
