import Foundation
import Testing
@testable import ParolaCore

@Suite("Segment shaping options")
struct SegmentShapingTests {
    private func transcript(_ segments: [TranscriptSegment]) -> Transcript {
        Transcript(segments: segments, language: "en", modelName: "openai_whisper-tiny")
    }

    private var fragments: Transcript {
        transcript([
            TranscriptSegment(id: 0, start: 0, end: 1.5, text: "Hello everyone and"),
            TranscriptSegment(id: 1, start: 1.6, end: 3, text: "welcome to the show."),
        ])
    }

    @Test("a Whisper run joins its fragments into sentences unless merging is turned off")
    func mergingFollowsTheOption() async {
        let joined = await TranscriptFinisher.finish(
            fragments, engine: .whisperKit, options: TranscriptionOptions(), audioURL: nil
        )
        let kept = await TranscriptFinisher.finish(
            fragments, engine: .whisperKit, options: TranscriptionOptions(mergesSentences: false), audioURL: nil
        )
        #expect(joined.segments.map(\.text) == ["Hello everyone and welcome to the show."])
        #expect(kept.segments.map(\.text) == ["Hello everyone and", "welcome to the show."])
    }

    private func timed(_ id: Int, _ start: Double, _ words: [(String, Double, Double)]) -> TranscriptSegment {
        let timings = words.enumerated().map { index, word in
            WordTiming(id: "\(id)-\(index)", word: word.0, start: word.1, end: word.2, probability: 0.9)
        }
        return TranscriptSegment(
            id: id, start: start, end: words.last?.2 ?? start,
            text: words.map(\.0).joined(separator: " "), words: timings
        )
    }

    @Test("a line that starts with a dash and a space loses both, and the dash's word timing, only when asked")
    func leadingDashFollowsTheOption() async throws {
        let input = transcript([
            timed(0, 0, [("-", 0, 0.1), ("Are", 0.1, 0.4), ("you", 0.4, 0.6), ("coming?", 0.6, 1)]),
            TranscriptSegment(id: 1, start: 1.2, end: 2, text: "- Yes."),
        ])
        let kept = await TranscriptFinisher.finish(
            input, engine: .parakeet, options: TranscriptionOptions(), audioURL: nil
        )
        let cleaned = await TranscriptFinisher.finish(
            input, engine: .parakeet, options: TranscriptionOptions(removesLeadingDashes: true), audioURL: nil
        )
        #expect(kept.segments.map(\.text) == ["- Are you coming?", "- Yes."])
        #expect(cleaned.segments.map(\.text) == ["Are you coming?", "Yes."])
        let words = try #require(cleaned.segments.first?.words)
        #expect(words.map(\.word) == ["Are", "you", "coming?"])
        #expect(words.first?.start == 0.1)
    }

    @Test("a dash with no space after it, one inside a line, or a line that is only a dash stays")
    func otherDashesStay() {
        let lines = ["-5 degrees tonight.", "Yes - and no.", "- ", "—Well, yes."]
        let input = lines.enumerated().map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: $1) }
        #expect(LeadingDashes.removed(from: input).map(\.text) == lines)
    }

    private func plain(_ text: String, start: Double = 0, end: Double = 10) -> TranscriptSegment {
        TranscriptSegment(id: 0, start: start, end: end, text: text, speaker: "Speaker 1")
    }

    @Test("a segment over the limit breaks at the sentence end nearest its middle, then again until each piece fits")
    func splitsAtSentenceEnds() async {
        let input = transcript([plain("First sentence here. Second sentence is right here. Third one.")])
        let kept = await TranscriptFinisher.finish(input, engine: .parakeet, options: TranscriptionOptions(), audioURL: nil)
        let split = await TranscriptFinisher.finish(
            input, engine: .parakeet, options: TranscriptionOptions(maximumSegmentLength: 40), audioURL: nil
        )
        #expect(kept.segments.count == 1)
        #expect(split.segments.map(\.text) == ["First sentence here.", "Second sentence is right here.", "Third one."])
        #expect(split.segments.map(\.id) == [0, 1, 2])
        #expect(split.segments.allSatisfy { $0.speaker == "Speaker 1" })
        #expect(split.segments.first?.start == 0)
        #expect(split.segments.last?.end == 10)
        #expect(zip(split.segments, split.segments.dropFirst()).allSatisfy { $0.end == $1.start && $0.start < $1.start })
    }

    @Test("with no sentence end, timed words break at the longest pause and keep their timings")
    func splitsAtPauses() throws {
        let words: [(String, Double, Double)] = [
            ("so", 0, 0.2), ("we", 0.2, 0.4), ("went", 0.4, 0.7), ("to", 0.7, 0.8), ("the", 0.8, 0.9), ("market", 0.9, 1.4),
            ("and", 2.4, 2.6), ("then", 2.6, 2.8), ("we", 2.8, 3), ("came", 3, 3.3), ("back", 3.3, 3.6), ("home", 3.6, 4),
        ]
        let out = SegmentLengthLimit.split([timed(0, 0, words)], maximum: 30)
        #expect(out.map(\.text) == ["so we went to the market", "and then we came back home"])
        #expect(out.map(\.start) == [0, 2.4])
        #expect(out.map(\.end) == [2.4, 4])
        #expect(try #require(out.last?.words).map(\.word) == ["and", "then", "we", "came", "back", "home"])
    }

    @Test("with neither, a comma breaks a long line, and nothing short or without spaces moves")
    func splitsAtCommasAndLeavesTheRest() {
        let comma = SegmentLengthLimit.split([plain("When we got there, the doors were already closed")], maximum: 30)
        #expect(comma.map(\.text) == ["When we got there,", "the doors were already closed"])
        #expect(comma.first.map { $0.end > 0 && $0.end < 10 } == true)

        let short = [plain("Short."), plain("これは句読点のない長い一文です")]
        #expect(SegmentLengthLimit.split(short, maximum: 10) == short)
        #expect(SegmentLengthLimit.split([plain("A b c d e f g h i j k l m n o p.")], maximum: 0).count == 1)
    }
}
