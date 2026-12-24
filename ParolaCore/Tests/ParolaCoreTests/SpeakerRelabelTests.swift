import Foundation
import Testing
import ParolaTestSupport
@preconcurrency import SpeakerKit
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

    private func relabelled(_ segments: [TranscriptSegment], voices: [(Int, Float, Float)]) async throws -> Transcript {
        let session = TranscriptionSession(observesMemoryPressure: false)
        let heard = voices.map { SpeakerSegment(speaker: .speakerId($0.0), startTime: $0.1, endTime: $0.2, frameRate: 100) }
        await session.useDiarization { bare, _, _ in
            DiarizationService.merge(
                transcript: bare, diarization: DiarizationResult(speakerCount: 2, totalFrames: 0, frameRate: 100, segments: heard)
            )
        }
        let relabelled = try await session.relabelSpeakers(
            transcript: Transcript(segments: segments, language: "it", modelName: "m", durationSeconds: 20),
            audioURL: URL(fileURLWithPath: "/tmp/none.wav"), numberOfSpeakers: nil
        )
        await session.unloadModel()
        return relabelled
    }

    @Test("a line two people share is cut, its first part keeps its id and break, and text edited by hand stays as edited")
    func cutsSharedLines() async throws {
        let stale = [
            WordTiming(id: "1-0", word: "Alle", start: 10, end: 11, probability: 1), WordTiming(id: "1-1", word: "novve.", start: 11, end: 14, probability: 1),
            WordTiming(id: "1-2", word: "Perfetto.", start: 16, end: 19, probability: 1),
        ]
        let result = try await relabelled(
            [
                TranscriptSegment(id: 0, start: 0, end: 9, text: "Ci vediamo lunedì? Sì, volentieri.", speaker: "Anna", paragraphBreak: true),
                TranscriptSegment(id: 1, start: 10, end: 19, text: "Alle nove. Perfetto.", speaker: "Anna", words: stale),
            ],
            voices: [(0, 0, 5), (1, 5.1, 14.2), (0, 14.4, 19)]
        )
        #expect(result.segments.map(\.text) == ["Ci vediamo lunedì?", "Sì, volentieri.", "Alle nove.", "Perfetto."])
        #expect(result.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 2", "Speaker 1"])
        #expect(result.segments.map(\.id) == [0, 2, 1, 3])
        #expect(result.segments.map(\.paragraphBreak) == [true, nil, nil, nil])
    }

    @Test("a line edited while its speakers were being found is not cut")
    func editedSinceStaysWhole() {
        let edited = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 9, text: "Ci vediamo martedì? Sì.")], language: "it", modelName: "m")
        var labelled = edited
        labelled.segments = [
            TranscriptSegment(id: 0, start: 0, end: 6, text: "Ci vediamo lunedì?", speaker: "Speaker 1"),
            TranscriptSegment(id: 1, start: 6, end: 9, text: "Sì.", speaker: "Speaker 2"),
        ]
        let result = edited.takingSpeakers(from: labelled)
        #expect(result.segments.map(\.text) == ["Ci vediamo martedì? Sì."])
        #expect(result.segments.map(\.speaker) == ["Speaker 1"])
    }

    @Test("a meeting's two sides are labelled again, so your side keeps its name")
    func meetingKeepsMe() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parola-relabel-sides-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let loud = TestAudio.sine(seconds: 1, hz: 220, amplitude: 0.5)
        let quiet = TestAudio.sine(seconds: 1, hz: 440, amplitude: 0.01)
        let stereo = try TestAudio.write(channels: [loud + quiet, quiet + loud], to: dir.appendingPathComponent("meeting.wav"))
        let session = TranscriptionSession(observesMemoryPressure: false)
        await session.useDiarization { bare, _, _ in
            var labelled = bare
            labelled.segments = bare.segments.map { segment in
                var copy = segment
                copy.speaker = "Speaker 1"
                return copy
            }
            return labelled
        }
        let meeting = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0.0, end: 0.9, text: "so what do you think", speaker: "Speaker 1"),
                TranscriptSegment(id: 1, start: 1.1, end: 1.9, text: "I think we ship it", speaker: "Me"),
            ],
            language: "en", modelName: "m", durationSeconds: 2
        )

        let relabelled = try await session.relabelSpeakers(
            transcript: meeting, audioURL: stereo, numberOfSpeakers: nil,
            speakerSides: SpeakerSides(stereo: stereo, meLabel: "Me")
        )
        await session.unloadModel()

        #expect(relabelled.segments.map(\.speaker) == ["Speaker 1", "Me"])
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
