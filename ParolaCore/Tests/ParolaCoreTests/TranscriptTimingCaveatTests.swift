import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript timing caveat")
struct TranscriptTimingCaveatTests {
    private func transcript(_ words: [[WordTiming]?], texts: [String]? = nil) -> Transcript {
        let segments = words.enumerated().map { index, list in
            TranscriptSegment(id: index, start: Double(index), end: Double(index) + 1, text: texts?[index] ?? "Line \(index).", words: list)
        }
        return Transcript(segments: segments, language: "en", modelName: "test")
    }

    private func word(_ text: String, estimated: Bool? = nil) -> WordTiming {
        WordTiming(id: "", word: text, start: 0, end: 0.5, probability: 1, estimated: estimated)
    }

    @Test("measured words need no caveat, even beside a few shared out after an edit")
    func measured() {
        #expect(transcript([[word("Line"), word("0.")]]).timingCaveat == nil)
        #expect(transcript([[word("Line"), word("0.", estimated: true)], nil]).timingCaveat == nil)
    }

    @Test("lines with no words are timed per segment; words that were all shared out are approximate")
    func caveats() {
        #expect(transcript([nil, []]).timingCaveat == .segmentsOnly)
        #expect(transcript([[word("Line", estimated: true)], nil]).timingCaveat == .approximate)
    }

    @Test("a transcript with no text has nothing to say about its times")
    func empty() {
        #expect(transcript([]).timingCaveat == nil)
        #expect(transcript([nil], texts: [" "]).timingCaveat == nil)
    }
}
