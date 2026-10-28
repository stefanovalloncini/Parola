import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript paragraph rule")
struct TranscriptParagraphRuleTests {
    @Test("a gap of exactly pauseSeconds breaks the paragraph")
    func exactGapBreaks() {
        let breaks = TranscriptParagraphRule.breaksParagraph(
            after: 10,
            start: 10 + TranscriptParagraphRule.pauseSeconds
        )
        #expect(breaks)
    }

    @Test("a smaller gap doesn't break the paragraph")
    func smallerGapDoesNotBreak() {
        let breaks = TranscriptParagraphRule.breaksParagraph(
            after: 10,
            start: 10 + TranscriptParagraphRule.pauseSeconds - 0.01
        )
        #expect(!breaks)
    }

    @Test("a nil previous end doesn't break the paragraph")
    func nilPreviousEndDoesNotBreak() {
        #expect(!TranscriptParagraphRule.breaksParagraph(after: nil, start: 0))
    }

    @Test("keeps a real speaker name")
    func keepsRealSpeaker() {
        #expect(TranscriptParagraphRule.speakerLabel(for: "Alice") == "Alice")
    }

    @Test("treats a nil speaker as no label")
    func nilIsNoLabel() {
        #expect(TranscriptParagraphRule.speakerLabel(for: nil) == nil)
    }

    @Test("treats an empty-string speaker as no label")
    func emptyIsNoLabel() {
        #expect(TranscriptParagraphRule.speakerLabel(for: "") == nil)
    }

    @Test("treats a whitespace-only speaker as no label")
    func whitespaceOnlyIsNoLabel() {
        #expect(TranscriptParagraphRule.speakerLabel(for: "  ") == nil)
    }

    @Test("drops a trailing newline from a padded speaker")
    func trailingNewlineTrimmed() {
        #expect(TranscriptParagraphRule.speakerLabel(for: "Alice\n") == "Alice")
    }

    @Test("trims surrounding whitespace from a padded speaker")
    func surroundingWhitespaceTrimmed() {
        #expect(TranscriptParagraphRule.speakerLabel(for: " Alice ") == "Alice")
    }

    @Test("flattens an internal newline joining two words to a single line")
    func internalNewlineFlattened() {
        #expect(TranscriptParagraphRule.speakerLabel(for: "Marco\nRossi") == "Marco Rossi")
    }

    private func voiceSegments(_ texts: [String], each seconds: Double) -> [TranscriptSegment] {
        texts.enumerated().map { index, text in
            TranscriptSegment(id: index, start: Double(index) * seconds, end: Double(index + 1) * seconds, text: text)
        }
    }

    @Test("a one-voice transcript opens a paragraph at the start, after a pause, and after a long run that ended a sentence")
    func singleVoiceParagraphs() {
        var voice = TranscriptParagraphRule.SingleVoiceParagraphs()
        let run = voiceSegments(Array(repeating: "Mid sentence", count: 10) + ["It ends.", "Next one."], each: 5)
        let opened = run.map { voice.opens($0) }
        #expect(opened[0])
        #expect(!opened[1...9].contains(true), "no break before the sentence ends, however long the run")
        #expect(!opened[10], "the segment that ends the sentence belongs to the paragraph")
        #expect(opened[11], "the next one opens after 45 s and a finished sentence")

        var paused = TranscriptParagraphRule.SingleVoiceParagraphs()
        let first = paused.opens(TranscriptSegment(id: 0, start: 0, end: 2, text: "One."))
        let second = paused.opens(TranscriptSegment(id: 1, start: 4, end: 6, text: "Two."))
        #expect(first && second)
    }

    @Test("a one-voice transcript copies with a blank line after six sentences, and a talk with names keeps its turns")
    func singleVoicePlainText() {
        let sentences = (1...8).map { "Sentence \($0)." }
        let text = TranscriptParagraphRule.plainText(segments: voiceSegments(sentences, each: 1), includeSpeakerLabels: false)
        let paragraphs = text.components(separatedBy: "\n\n")
        #expect(paragraphs.count == 2)
        #expect(paragraphs[0].components(separatedBy: " ").count == 12)

        var turns = voiceSegments(sentences, each: 1)
        turns[0].speaker = "Ada"
        turns[4].speaker = "Grace"
        let named = TranscriptParagraphRule.plainText(segments: turns, includeSpeakerLabels: true)
        #expect(named.hasPrefix("Ada\nSentence 1."))
        #expect(named.contains("\n\nGrace\nSentence 5."))
    }
}
