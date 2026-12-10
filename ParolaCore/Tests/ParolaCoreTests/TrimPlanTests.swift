import Foundation
import Testing
@testable import ParolaCore

@Suite("Trim plan")
struct TrimPlanTests {
    @Test("ranges are clamped, rounded to whole frames, sorted and merged")
    func normalises() throws {
        let plan = try #require(TrimPlan(
            removing: [8..<9, -2..<1.00004, 0.5..<2, 15..<40, 30..<40, 8.5..<8.7],
            duration: 20, sampleRate: 10_000
        ))
        #expect(plan.removed == [0..<2, 8..<9, 15..<20])
        #expect(plan.removedSeconds == 8)
        #expect(plan.keptDuration == 12)
        #expect(plan.kept == [2..<8, 9..<15])
    }

    @Test("an interior bound lands on a whole frame")
    func roundsToFrames() throws {
        let plan = try #require(TrimPlan(removing: [1.00003..<2.00007], duration: 10, sampleRate: 16_000))
        let frames = plan.removedFrames(rate: 16_000, frames: 160_000)
        #expect(frames == [16_000..<32_001])
        #expect(plan.removed[0].lowerBound * 16_000 == (plan.removed[0].lowerBound * 16_000).rounded())
    }

    @Test("nothing to remove, or less than a second left, gives no plan")
    func refusesEmptyOrTooMuch() {
        #expect(TrimPlan(removing: [], duration: 10, sampleRate: 16_000) == nil)
        #expect(TrimPlan(removing: [12..<14, 3..<3], duration: 10, sampleRate: 16_000) == nil)
        #expect(TrimPlan(removing: [0..<9.5], duration: 10, sampleRate: 16_000) == nil)
        #expect(TrimPlan(removing: [0..<9], duration: 10, sampleRate: 16_000) != nil)
    }

    @Test("a time moves back by every cut before it; inside a cut it lands on the join, and a cut's end is kept")
    func positions() throws {
        let plan = try #require(TrimPlan(removing: [2..<4, 6..<7], duration: 10, sampleRate: 1_000))
        #expect(plan.position(of: 1) == .kept(1))
        #expect(plan.position(of: 2) == .cut(at: 2))
        #expect(plan.position(of: 3.5) == .cut(at: 2))
        #expect(plan.position(of: 4) == .kept(2))
        #expect(plan.position(of: 6.5) == .cut(at: 4))
        #expect(plan.position(of: 7) == .kept(4))
        #expect(plan.position(of: 10) == .kept(7))
    }

    @Test("past the end of a trailing cut is still cut, and past the end of the file stays at the new end")
    func trailingCut() throws {
        let tail = try #require(TrimPlan(removing: [8..<Double.infinity], duration: 10, sampleRate: 1_000))
        #expect(tail.position(of: 10.4) == .cut(at: 8))
        let head = try #require(TrimPlan(removing: [0..<2], duration: 10, sampleRate: 1_000))
        #expect(head.position(of: 10.4) == .kept(8))
    }

    @Test("a span joins across a middle cut and starts at the join when its start is cut")
    func spans() throws {
        let plan = try #require(TrimPlan(removing: [2..<4], duration: 10, sampleRate: 1_000))
        #expect(plan.span(from: 1, to: 5) == 1..<3)
        #expect(plan.span(from: 3, to: 5) == 2..<3)
        #expect(plan.span(from: 1, to: 3) == 1..<2)
        #expect(plan.span(from: 2.5, to: 3.5) == nil)
        #expect(plan.span(from: 3, to: 4) == nil)
        #expect(plan.span(from: 5, to: 5) == 3..<3)
        #expect(plan.span(from: 3, to: 3) == nil)
    }

    @Test("speech bounds pad the first and last words and leave out what is already speech")
    func speechBounds() {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 1, end: 3, text: "   "),
                TranscriptSegment(id: 1, start: 2.5, end: 5, text: "Ciao a tutti", words: [
                    WordTiming(id: "1-0", word: "Ciao", start: 3, end: 3.4, probability: 1),
                    WordTiming(id: "1-1", word: "a", start: 3.5, end: 3.6, probability: 1),
                    WordTiming(id: "1-2", word: "tutti", start: 3.7, end: 4.2, probability: 1),
                ]),
                TranscriptSegment(id: 2, start: 6, end: 8, text: "Fine."),
            ],
            language: "it", modelName: "m"
        )
        #expect(TrimPlan.speechBounds(of: transcript, duration: 20) == [0..<2.5, 8.5..<20])
        #expect(TrimPlan.speechBounds(of: transcript, duration: 8.2) == [0..<2.5])
        #expect(TrimPlan.speechBounds(of: Transcript(segments: [], language: "it", modelName: "m"), duration: 20).isEmpty)
    }
}
