import Foundation
import Testing
import ParolaCore

@Suite("Speaker timeline")
struct SpeakerTimelineTests {
    private func line(_ id: Int, _ start: Double, _ end: Double, _ speaker: String?) -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: "words", speaker: speaker)
    }

    private func span(_ speaker: String, _ start: Double, _ end: Double) -> SpeakerSpan {
        SpeakerSpan(speaker: speaker, start: start, end: end)
    }

    @Test("one speaker's lines join across a pause under a second and stay apart across a longer one")
    func joinsShortPauses() {
        let spans = SpeakerTimeline.spans(of: [
            line(0, 0, 2, "A"),
            line(1, 2.6, 4, "A"),
            line(2, 5.2, 7, "A"),
            line(3, 8, 9, "B"),
            line(4, 9.99, 11, "B"),
        ])
        #expect(spans == [span("A", 0, 4), span("A", 5.2, 7), span("B", 8, 11)])
    }

    @Test("spans come out in time order whatever order the lines are in")
    func timeOrder() {
        let spans = SpeakerTimeline.spans(of: [
            line(0, 20, 22, "B"),
            line(1, 0, 3, "A"),
            line(2, 10, 12, "C"),
            line(3, 5, 6, "B"),
        ])
        #expect(spans.map(\.start) == [0, 5, 10, 20])
        #expect(spans.map(\.speaker) == ["A", "B", "C", "B"])
    }

    @Test("a transcript with one speaker, or none, gives no spans")
    func oneSpeakerGivesNothing() {
        #expect(SpeakerTimeline.spans(of: [line(0, 0, 2, "A"), line(1, 3, 5, "A")]).isEmpty)
        #expect(SpeakerTimeline.spans(of: [line(0, 0, 2, nil), line(1, 3, 5, nil)]).isEmpty)
        #expect(SpeakerTimeline.spans(of: []).isEmpty)
    }

    @Test("a line with no speaker is nobody's: it leaves a gap and doesn't count as a second speaker")
    func unassignedLine() {
        #expect(SpeakerTimeline.spans(of: [line(0, 0, 2, "A"), line(1, 2, 6, nil), line(2, 6, 8, "")]).isEmpty)
        let spans = SpeakerTimeline.spans(of: [
            line(0, 0, 2, "A"),
            line(1, 2, 6, nil),
            line(2, 6, 8, "B"),
            line(3, 8, 8.5, ""),
            line(4, 8.5, 10, "B"),
        ])
        #expect(spans == [span("A", 0, 2), span("B", 6, 10)])
    }

    @Test("zero-length and backwards lines are left out, and don't make a second speaker")
    func zeroLength() {
        #expect(SpeakerTimeline.spans(of: [line(0, 0, 5, "A"), line(1, 3, 3, "B"), line(2, 4, 2, "C")]).isEmpty)
        let spans = SpeakerTimeline.spans(of: [line(0, 0, 5, "A"), line(1, 6, 6, "A"), line(2, 7, 9, "B")])
        #expect(spans == [span("A", 0, 5), span("B", 7, 9)])
    }

    @Test("where two tracks overlap, the one who started later holds the stretch and the other resumes after")
    func overlappingTracks() {
        let spans = SpeakerTimeline.spans(of: [
            line(0, 0, 10, "Me"),
            line(1, 4, 6, "Them"),
            line(2, 9, 14, "Them"),
            line(3, 12, 13, "Me"),
        ])
        #expect(spans == [
            span("Me", 0, 4),
            span("Them", 4, 6),
            span("Me", 6, 9),
            span("Them", 9, 12),
            span("Me", 12, 13),
            span("Them", 13, 14),
        ])
        for (earlier, later) in zip(spans, spans.dropFirst()) {
            #expect(earlier.end <= later.start)
        }
    }

    @Test("two lines starting together: the shorter shows, then the longer runs on")
    func sameStart() {
        let spans = SpeakerTimeline.spans(of: [line(0, 0, 10, "A"), line(1, 0, 3, "B")])
        #expect(spans == [span("B", 0, 3), span("A", 3, 10)])
    }

    @Test("spans that would show one colour give none, as when one speaker's line hides the other's only one")
    func hiddenSpeaker() {
        #expect(SpeakerTimeline.spans(of: [line(0, 0, 4, "A"), line(1, 0, 4, "B")]).isEmpty)
    }

    @Test("spans under a point wide are left out, and the speaker they cut joins up again")
    func slivers() {
        let spans = [span("A", 0, 50), span("B", 50, 50.4), span("A", 50.4, 70), span("B", 70, 71), span("A", 71, 100)]
        #expect(SpeakerTimeline.drawn(spans, duration: 100, points: 100) == [
            span("A", 0, 70), span("B", 70, 71), span("A", 71, 100),
        ])
        #expect(SpeakerTimeline.drawn(spans, duration: 100, points: 500) == spans)
        #expect(SpeakerTimeline.drawn(spans, duration: 100, points: 0).isEmpty)
        #expect(SpeakerTimeline.drawn(spans, duration: 0, points: 100).isEmpty)
    }

    @Test("a short remark on its own stays out, even one that fills most of a point")
    func loneRemark() {
        let spans = [span("A", 0, 40), span("B", 60, 60.8), span("A", 80, 100)]
        #expect(SpeakerTimeline.drawn(spans, duration: 100, points: 100) == [span("A", 0, 40), span("A", 80, 100)])
    }

    @Test("where every turn is under a point, each point goes to whoever talks most in it")
    func busyStretch() {
        let spans = [span("A", 0, 6), span("B", 6, 13), span("A", 13, 16), span("B", 16, 20), span("A", 20, 25.5), span("B", 25.5, 30)]
        #expect(SpeakerTimeline.drawn(spans, duration: 30, points: 3) == [span("A", 0, 10), span("B", 10, 20), span("A", 20, 30)])
    }

    @Test("busy points fill only where no span a point wide or more reaches")
    func busyBesideLongTurns() {
        let spans = [
            span("A", 0, 15), span("B", 15, 19), span("A", 19, 22), span("B", 22, 29), span("A", 29, 31), span("B", 31, 33),
            span("C", 38, 50),
        ]
        #expect(SpeakerTimeline.drawn(spans, duration: 50, points: 5) == [span("A", 0, 15), span("B", 20, 30), span("C", 38, 50)])
    }

    @Test("drawn spans are cut to the recording's length")
    func cutToLength() {
        let spans = [span("A", 0, 40), span("B", 40, 80), span("A", 90, 120)]
        #expect(SpeakerTimeline.drawn(spans, duration: 60, points: 240) == [span("A", 0, 40), span("B", 40, 60)])
    }

    @Test("the speaker at a time is the span's that holds it, and nobody in a gap")
    func speakerAtTime() {
        let spans = [span("A", 0, 4), span("B", 6, 10), span("A", 10, 12)]
        #expect(SpeakerTimeline.speaker(at: 2, in: spans) == "A")
        #expect(SpeakerTimeline.speaker(at: 5, in: spans) == nil)
        #expect(SpeakerTimeline.speaker(at: 6, in: spans) == "B")
        #expect(SpeakerTimeline.speaker(at: 10, in: spans) == "A")
        #expect(SpeakerTimeline.speaker(at: 13, in: spans) == nil)
        #expect(SpeakerTimeline.speaker(at: -1, in: spans) == nil)
        #expect(SpeakerTimeline.speaker(at: 1, in: []) == nil)
    }
}
