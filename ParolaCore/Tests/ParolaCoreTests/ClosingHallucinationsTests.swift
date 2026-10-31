import Foundation
import Testing

@testable import ParolaCore

@Suite("Closing lines nobody said")
struct ClosingHallucinationsTests {
    private struct Probe: SegmentEnergyProbe {
        var silent: Range<Double> = 0..<0

        func windowEnergies() -> [Double] { [0.25, 0.2, 0.18, 0.22] }

        func energy(from start: Double, to end: Double) -> Double? { silent.contains(start) ? 0.003 : 0.2 }
    }

    private let speech = [
        TranscriptSegment(id: 0, start: 0, end: 6, text: "Questa metrica è robusta rispetto agli outlier"),
        TranscriptSegment(id: 1, start: 6, end: 11, text: "perché non eleva al quadrato le differenze."),
    ]

    @Test("the second copy of a line decoded over the same time goes, a repeat later on stays")
    func dropsOverlappingRepeat() {
        let segments = speech + [
            TranscriptSegment(id: 2, start: 593.18, end: 596.18, text: "Grazie a tutti."),
            TranscriptSegment(id: 3, start: 594.5, end: 597.5, text: "Grazie a tutti."),
            TranscriptSegment(id: 4, start: 700, end: 703, text: "Grazie a tutti."),
        ]
        let out = ClosingHallucinations.droppingOverlappingRepeats(segments)
        #expect(out.map(\.id) == [0, 1, 2, 4])
    }

    @Test("a line over silence at the end goes, with a stretched phrase over noise; silence and stretches before the end stay")
    func dropsTheClosingStretch() {
        let closed = speech + [TranscriptSegment(id: 2, start: 11, end: 12, text: "Grazie.")]
        #expect(ClosingHallucinations.dropped(from: closed, probe: Probe(silent: 11..<20), duration: 12) == speech)

        let stretched = speech + [TranscriptSegment(id: 2, start: 11, end: 37, text: "Grazie a tutti.")]
        #expect(ClosingHallucinations.dropped(from: stretched, probe: Probe(), duration: 37.5) == speech)
        #expect(ClosingHallucinations.dropped(from: stretched, probe: Probe(), duration: 120) == stretched)

        let pause = [
            TranscriptSegment(id: 0, start: 0, end: 6, text: "Questa metrica è robusta"),
            TranscriptSegment(id: 1, start: 6, end: 7, text: "Ok."),
            TranscriptSegment(id: 2, start: 7, end: 12, text: "perché non eleva al quadrato."),
        ]
        #expect(ClosingHallucinations.dropped(from: pause, probe: Probe(silent: 6..<7), duration: 12) == pause)
    }

    @Test("a closing line someone said is kept")
    func keepsARealClosingLine() {
        let spoken = speech + [TranscriptSegment(id: 2, start: 11, end: 12.5, text: "Grazie a tutti.")]
        #expect(ClosingHallucinations.dropped(from: spoken, probe: Probe(), duration: 12.5) == spoken)
    }
}
