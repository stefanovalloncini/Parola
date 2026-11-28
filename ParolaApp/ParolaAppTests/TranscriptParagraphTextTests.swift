import Foundation
import Testing
import ParolaCore
@testable import Parola

@MainActor
@Suite("Paragraphed transcript text")
struct TranscriptParagraphTextTests {

    private func segment(
        _ id: Int,
        _ text: String,
        start: Double,
        end: Double,
        speaker: String? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: text, speaker: speaker)
    }

    @Test("the copied text reads the way the pane renders it")
    func matchesRenderedChunks() {
        let segments = [
            segment(0, "Hi.", start: 0, end: 4, speaker: "Alice"),
            segment(1, "Still me.", start: 8, end: 12, speaker: "Alice"),
            segment(2, "Yo.", start: 12, end: 16, speaker: "Bob")
        ]
        func rendered(_ segments: [TranscriptSegment], names: Bool) -> String {
            ContinuousChunks.build(
                segments: segments,
                useSpeakerColor: names,
                primaryText: DS.Color.primaryText,
                favoriteColor: DS.Color.accent,
                favorites: [],
                translations: [:],
                translationColor: DS.Color.secondaryText
            ).map(ContinuousChunks.turnText).joined(separator: "\n\n")
        }

        #expect(rendered(segments, names: true) == TranscriptParagraphRule.plainText(segments: segments, includeSpeakerLabels: true))
        #expect(rendered(segments, names: false) == TranscriptParagraphRule.plainText(segments: segments, includeSpeakerLabels: false))
    }
}
