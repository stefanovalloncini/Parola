import Foundation
import Testing
import ParolaCore
@testable import Parola

@MainActor
@Suite("Find matches on the scrubber")
struct FindScrubberTicksTests {
    private static func words(_ pairs: [(String, Double)], segment: Int = 0) -> [WordTiming] {
        pairs.enumerated().map { index, pair in
            WordTiming(id: "\(segment)-\(index)", word: pair.0, start: pair.1, end: pair.1 + 0.4, probability: 1)
        }
    }

    @Test("a match takes its word's start when the segment has word timings")
    func timeFromWords() {
        let segment = TranscriptSegment(
            id: 0, start: 10, end: 14, text: "We moved the budget forward.",
            words: Self.words([("We", 10), ("moved", 10.5), ("the", 11), ("budget", 12.2), ("forward.", 13)])
        )
        #expect(TranscriptFinder.matchTime(offset: 13, in: segment) == 12.2)
        #expect(TranscriptFinder.matchTime(offset: 15, in: segment) == 12.2)
        #expect(TranscriptFinder.matchTime(offset: 0, in: segment) == 10)
    }

    @Test("words split unlike the text still land on a word in proportion")
    func timeFromUnevenWords() {
        let segment = TranscriptSegment(
            id: 0, start: 0, end: 4, text: "one two three four",
            words: Self.words([("one", 0), ("two", 1), ("three", 2), ("four", 3), ("five", 3.5), ("six", 3.8), ("seven", 3.9), ("eight", 3.95)])
        )
        #expect(TranscriptFinder.matchTime(offset: 8, in: segment) == 3.5)
    }

    @Test("without word timings a match sits at its share of the segment")
    func timeWithoutWords() {
        let segment = TranscriptSegment(id: 0, start: 10, end: 20, text: "0123456789")
        #expect(TranscriptFinder.matchTime(offset: 5, in: segment) == 15)
        #expect(TranscriptFinder.matchTime(offset: 0, in: segment) == 10)
    }

    @Test("a segment with no length gives no time")
    func noTimeForAnEmptySpan() {
        let segment = TranscriptSegment(id: 0, start: 3, end: 3, text: "budget")
        #expect(TranscriptFinder.matchTime(offset: 0, in: segment) == nil)
    }

    @Test("times become ratios clamped to the duration, none when it is zero")
    func ratios() {
        #expect(FindScrubberTicks.ratios(times: [0, 25, nil, 150, -2], duration: 100) == [0, 0.25, nil, 1, 0])
        #expect(FindScrubberTicks.ratios(times: [5], duration: 0) == [])
    }

    @Test("a click takes the nearest tick within reach, the first of two on one pixel, nothing out of reach")
    func nearestTick() {
        #expect(FindTickHit.nearest(to: 52, positions: [10, 50, 90], slop: 6) == 1)
        #expect(FindTickHit.nearest(to: 30, positions: [10, 50, 90], slop: 6) == nil)
        #expect(FindTickHit.nearest(to: 50, positions: [10, 50, 50], slop: 6) == 1)
        #expect(FindTickHit.nearest(to: 50, positions: [nil, 49, nil], slop: 6) == 1)
        #expect(FindTickHit.nearest(to: 50, positions: [], slop: 6) == nil)
    }

    @Test("a click on the strip maps through the knob's travel")
    func clickOnStrip() {
        let ratios: [Double?] = [0, 0.5, nil, 1]
        #expect(FindScrubberTicks.index(atX: 107, ratios: ratios, width: 214, inset: 7) == 1)
        #expect(FindScrubberTicks.index(atX: 205, ratios: ratios, width: 214, inset: 7) == 3)
        #expect(FindScrubberTicks.index(atX: 60, ratios: ratios, width: 214, inset: 7) == nil)
    }

    @Test("the scroller track keeps its nearest-tick rule")
    func scrollerTrackRule() {
        #expect(FindMarkTrack.markIndex(at: 6, fractions: [0, 0.5, 1], height: 112) == 0)
        #expect(FindMarkTrack.markIndex(at: 56, fractions: [0, 0.5, 1], height: 112) == 1)
        #expect(FindMarkTrack.markIndex(at: 30, fractions: [0, 0.5, 1], height: 112) == nil)
    }

    @Test("the finder publishes match times with its scan and clears them when the query empties or the bar closes")
    func finderPublishesTimes() {
        let find = TranscriptFinder()
        find.transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 10, text: "budget here"),
                TranscriptSegment(id: 1, start: 10, end: 10, text: "budget lost"),
                TranscriptSegment(id: 2, start: 20, end: 30, text: "the budget"),
            ],
            language: "en", modelName: "tiny"
        )
        find.isOpen = true
        find.query = "budget"
        find.rescanNow()
        #expect(find.matchTimes == [0, nil, 24])

        find.query = ""
        find.rescanNow()
        #expect(find.matchTimes.isEmpty)

        find.query = "budget"
        find.rescanNow()
        #expect(find.matchTimes.count == 3)
        find.close()
        #expect(find.matchTimes.isEmpty)
    }

    @Test("the tick view equals itself across playhead moves and changes with the current match")
    func tickViewEquality() {
        let ratios: [Double?] = [0.1, 0.5]
        #expect(FindScrubberTicks(ratios: ratios, current: 0, inset: 7) == FindScrubberTicks(ratios: ratios, current: 0, inset: 7))
        #expect(FindScrubberTicks(ratios: ratios, current: 0, inset: 7) != FindScrubberTicks(ratios: ratios, current: 1, inset: 7))
    }
}
