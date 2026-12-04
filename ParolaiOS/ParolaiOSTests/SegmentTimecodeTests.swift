import Foundation
import Testing
@testable import Parola
import ParolaCore

@MainActor
@Suite("Segment start timecode")
struct SegmentTimecodeTests {
    @Test("floors fractional seconds instead of rounding up")
    func floorsFractionalSeconds() {
        #expect(TranscriptDetailView.segmentTimecode(22.8) == "0:22")
        #expect(TranscriptDetailView.segmentTimecode(14.9) == "0:14")
    }

    @Test("shows minutes without a leading zero")
    func minutesWithoutPadding() {
        #expect(TranscriptDetailView.segmentTimecode(0) == "0:00")
        #expect(TranscriptDetailView.segmentTimecode(5) == "0:05")
        #expect(TranscriptDetailView.segmentTimecode(83) == "1:23")
    }

    @Test("switches to H:MM:SS past an hour and still floors")
    func hoursFloor() {
        #expect(TranscriptDetailView.segmentTimecode(3605.5) == "1:00:05")
    }
}
