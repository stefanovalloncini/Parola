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
}
