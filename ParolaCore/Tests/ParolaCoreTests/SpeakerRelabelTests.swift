import Foundation
import Testing
@testable import ParolaCore

@Suite("Relabel speakers")
struct SpeakerRelabelTests {
    private func transcript() -> Transcript {
        let words = [
            WordTiming(id: "1-0", word: "Right", start: 3, end: 3.4, probability: 0.9, speaker: "Speaker 1"),
            WordTiming(id: "1-1", word: "then.", start: 3.4, end: 4, probability: 0.9, speaker: "Speaker 1"),
        ]
        return Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "Hello there.", speaker: "Anna"),
                TranscriptSegment(id: 1, start: 3, end: 4, text: "Right then.", speaker: "Speaker 1", words: words),
                TranscriptSegment(id: 2, start: 5, end: 6, text: "Okay.", speaker: "Speaker 2"),
            ],
            language: "en", modelName: "m", durationSeconds: 6
        )
    }

    @Test("the new labels replace the old ones and nothing else about the segments moves")
    func replacesLabelsOnly() async throws {
        let session = TranscriptionSession(observesMemoryPressure: false)
        await session.useDiarization { bare, _, count in
            var labelled = bare
            labelled.segments = bare.segments.enumerated().map { index, segment in
                var copy = segment
                copy.text = "changed"
                copy.speaker = "Speaker \(index % (count ?? 2) + 1)"
                return copy
            }
            return labelled
        }
        let original = transcript()

        let relabelled = try await session.relabelSpeakers(
            transcript: original, audioURL: URL(fileURLWithPath: "/tmp/none.wav"), numberOfSpeakers: 3
        )
        await session.unloadModel()

        #expect(relabelled.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 3"])
        #expect(relabelled.segments.map(\.text) == original.segments.map(\.text))
        #expect(relabelled.segments.map(\.id) == original.segments.map(\.id))
        #expect(relabelled.segments.map(\.start) == original.segments.map(\.start))
        #expect(relabelled.segments.map(\.end) == original.segments.map(\.end))
        #expect(relabelled.segments[1].words?.map(\.word) == ["Right", "then."])
        #expect(relabelled.segments[1].words?.allSatisfy { $0.speaker == "Speaker 2" } == true)
    }

    @Test("a failing diarizer reaches the caller as its own error")
    func failureReachesTheCaller() async throws {
        struct Boom: Error {}
        let session = TranscriptionSession(observesMemoryPressure: false)
        await session.useDiarization { _, _, _ in throw Boom() }
        let original = transcript()

        await #expect(throws: Boom.self) {
            _ = try await session.relabelSpeakers(
                transcript: original, audioURL: URL(fileURLWithPath: "/tmp/none.wav"), numberOfSpeakers: nil
            )
        }
        await session.unloadModel()
    }
}
