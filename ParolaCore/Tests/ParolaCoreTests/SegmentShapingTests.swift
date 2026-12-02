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
}
