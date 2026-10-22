import Foundation
import Testing
@testable import ParolaCore

@Suite("Paragraphed transcript text")
struct TranscriptPlainTextTests {

    private func segment(
        _ id: Int,
        _ text: String,
        start: Double,
        end: Double,
        speaker: String? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: text, speaker: speaker)
    }

    private func text(_ segments: [TranscriptSegment], labels: Bool = false) -> String {
        TranscriptParagraphRule.plainText(segments: segments, includeSpeakerLabels: labels)
    }

    @Test("a speaker change puts a blank line between the paragraphs")
    func speakerChangeSeparatesParagraphs() {
        let segments = [
            segment(0, "Hi.", start: 0, end: 4, speaker: "Alice"),
            segment(1, "Yo.", start: 4, end: 8, speaker: "Bob")
        ]
        #expect(text(segments, labels: true) == "Alice\nHi.\n\nBob\nYo.")
    }

    @Test("a pause at the threshold puts a blank line between the paragraphs")
    func pauseSeparatesParagraphs() {
        let segments = [
            segment(0, "First.", start: 0, end: 4),
            segment(1, "Second.", start: 4 + TranscriptParagraphRule.pauseSeconds, end: 12)
        ]
        #expect(text(segments) == "First.\n\nSecond.")
    }

    @Test("a pause under the threshold keeps one paragraph")
    func shortPauseKeepsOneParagraph() {
        let segments = [
            segment(0, "First.", start: 0, end: 4),
            segment(1, "Second.", start: 5.4, end: 12)
        ]
        #expect(text(segments) == "First. Second.")
    }

    @Test("without speaker labels a long pause between speakers still breaks the paragraph")
    func unlabelledSpeakerChangeStillBreaks() {
        let segments = [
            segment(0, "Hi.", start: 0, end: 4, speaker: "Alice"),
            segment(1, "Yo.", start: 8, end: 12, speaker: "Bob")
        ]
        #expect(text(segments) == "Hi.\n\nYo.")
    }

    @Test("a whitespace-only segment leaves no stray space or blank line")
    func blankSegmentLeavesNoArtefact() {
        let segments = [
            segment(0, "First.", start: 0, end: 4),
            segment(1, "   ", start: 4, end: 5),
            segment(2, "Second.", start: 5, end: 9)
        ]
        #expect(text(segments) == "First. Second.")
    }

    @Test("no segments yield an empty string")
    func emptyInput() {
        #expect(text([]) == "")
    }

    @Test("a transcript names its speakers once two or more speak, and never for one")
    func namesFollowTheSpeakerCount() {
        let two = Transcript(
            segments: [
                segment(0, "Hi.", start: 0, end: 4, speaker: "Alice"),
                segment(1, "Yo.", start: 4, end: 8, speaker: "Bob"),
            ],
            language: "en", modelName: "stub"
        )
        let one = Transcript(
            segments: [
                segment(0, "Hi.", start: 0, end: 4, speaker: "Alice"),
                segment(1, "Yo.", start: 4, end: 8, speaker: "Alice"),
            ],
            language: "en", modelName: "stub"
        )

        #expect(TranscriptParagraphRule.plainText(of: two) == "Alice\nHi.\n\nBob\nYo.")
        #expect(TranscriptParagraphRule.plainText(of: one) == "Hi. Yo.")
    }
}
