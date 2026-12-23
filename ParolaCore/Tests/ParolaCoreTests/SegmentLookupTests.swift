import Foundation
import Testing
@testable import ParolaCore

private extension [TranscriptSegment] {
    func covering(_ time: Double) -> Int? { binarySearchSegmentIndex(coveringTime: time).map { self[$0].id } }
}

@Suite("Segment lookup binary search")
struct SegmentLookupTests {
    @Test("finds segment covering exact start")
    func startTime() {
        let segments = [
            TranscriptSegment(id: 1, start: 0, end: 1, text: "a"),
            TranscriptSegment(id: 2, start: 1, end: 2, text: "b"),
            TranscriptSegment(id: 3, start: 2, end: 3, text: "c"),
        ]
        #expect(segments.covering(0) == 1)
        #expect(segments.covering(1.5) == 2)
        #expect(segments.covering(2.9) == 3)
    }

    @Test("returns nil for time outside any segment")
    func outside() {
        let segments = [
            TranscriptSegment(id: 1, start: 0, end: 1, text: "a"),
            TranscriptSegment(id: 2, start: 2, end: 3, text: "b"),
        ]
        #expect(segments.covering(1.5) == nil)
        #expect(segments.covering(-1) == nil)
        #expect(segments.covering(5) == nil)
    }

    @Test("empty segments returns nil")
    func empty() {
        let segments: [TranscriptSegment] = []
        #expect(segments.covering(0) == nil)
    }

    @Test("works on a large sorted set")
    func large() {
        let segments = (0..<1000).map {
            TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 0.9, text: "")
        }
        #expect(segments.covering(500.5) == 500)
        #expect(segments.covering(999.5) == 999)
    }

    @Test("a time inside a long turn is found when a short line overlaps its start, as crosstalk leaves them")
    func overlappingSegments() {
        let segments = [
            TranscriptSegment(id: 1, start: 0, end: 10, text: "A long turn"),
            TranscriptSegment(id: 2, start: 3, end: 4, text: "Yeah"),
            TranscriptSegment(id: 3, start: 11, end: 12, text: "C"),
        ]
        #expect(segments.covering(6) == 1)
        #expect(segments.covering(3.5) == 2)
        #expect(segments.covering(10.5) == nil)
        #expect(segments.binarySearchSegmentIndex(coveringTime: 9) == 0)
    }
}
