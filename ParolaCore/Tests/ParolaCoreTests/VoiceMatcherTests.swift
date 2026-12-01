import Foundation
import Testing
@testable import ParolaCore

@Suite("Voice matcher")
struct VoiceMatcherTests {
    private let anna = UUID()
    private let bruno = UUID()

    /// A unit vector at `similarity` to the first axis, so cosine scores against `axis(0)` are exact.
    private func near(_ similarity: Float, side: Int = 1) -> [Float] {
        var v = [Float](repeating: 0, count: 4)
        v[0] = similarity
        v[side] = (1 - similarity * similarity).squareRoot()
        return v
    }

    private func axis(_ index: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 4)
        v[index] = 1
        return v
    }

    private func voice(_ embeddings: [Float]...) -> [VoiceSample] {
        embeddings.map { VoiceSample(embedding: $0, seconds: 20, entryID: "old", speaker: "x", source: .file) }
    }

    private func candidate(_ speaker: String, _ embedding: [Float], seconds: Double = 30) -> VoiceCandidate {
        VoiceCandidate(speaker: speaker, embedding: embedding, seconds: seconds)
    }

    @Test("a speaker with less than the minimum speech is never matched")
    func underMinimumSpeech() {
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", axis(0), seconds: 7.9)], against: [anna: voice(axis(0))]
        )
        #expect(matches.isEmpty)
    }

    @Test("a clear match names the speaker with the best sample's similarity")
    func clearMatch() throws {
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", axis(0))], against: [anna: voice(axis(2), near(0.9)), bruno: voice(axis(3))]
        )
        let match = try #require(matches.first)
        #expect(matches.count == 1)
        #expect(match.speaker == "Speaker 1")
        #expect(match.person == anna)
        #expect(abs(match.similarity - 0.9) < 0.001)
    }

    @Test("two speakers never take one person: the closer wins and the other goes without")
    func onePersonOneSpeaker() {
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", near(0.85)), candidate("Speaker 2", near(0.95, side: 2))],
            against: [anna: voice(axis(0))]
        )
        #expect(matches.map(\.speaker) == ["Speaker 2"])
        #expect(matches.map(\.person) == [anna])
    }

    @Test("the speaker that loses a person still gets its own next person when that one clears the bars")
    func loserTakesNextPerson() {
        let speaker1: [Float] = [0.92, 0.19, 0.3428, 0]
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", speaker1), candidate("Speaker 2", axis(0))],
            against: [anna: voice(axis(0)), bruno: voice([0.8, 0.6, 0, 0])]
        )
        let named = Dictionary(uniqueKeysWithValues: matches.map { ($0.speaker, $0.person) })
        #expect(named["Speaker 2"] == anna)
        #expect(named["Speaker 1"] == bruno)
    }

    @Test("a best score within the margin of the second-best person is no match")
    func withinMargin() {
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", axis(0))], against: [anna: voice(near(0.92)), bruno: voice(near(0.85, side: 2))]
        )
        #expect(matches.isEmpty)
    }

    @Test("a score under the threshold is no match")
    func underThreshold() {
        let matches = VoiceMatcher.match([candidate("Speaker 1", axis(0))], against: [anna: voice(near(0.79))])
        #expect(matches.isEmpty)
    }

    @Test("a person rejected for the entry or already in it is skipped", arguments: ["rejected", "present"])
    func skippedPerson(_ why: String) {
        let excluded: Set<UUID> = [anna]
        let matches = VoiceMatcher.match(
            [candidate("Speaker 1", axis(0))],
            against: [anna: voice(axis(0)), bruno: voice(near(0.88))],
            present: why == "present" ? excluded : [],
            rejected: why == "rejected" ? excluded : []
        )
        #expect(matches.map(\.person) == [bruno])
    }

    @Test("Unknown is never matched")
    func unknownNeverMatched() {
        let matches = VoiceMatcher.match([candidate("Unknown", axis(0))], against: [anna: voice(axis(0))])
        #expect(matches.isEmpty)
    }

    @Test("with no known voices nothing is matched")
    func noVoices() {
        #expect(VoiceMatcher.match([candidate("Speaker 1", axis(0))], against: [:]).isEmpty)
    }

    @Test("the starting numbers are 0.80, 0.10, 8 s of speech and three stretches of 10 s")
    func startingNumbers() {
        let calibrated = VoiceMatching(
            threshold: 0.80, margin: 0.10, minimumSpeechSeconds: 8, stretchSeconds: 10, stretchCount: 3
        )
        #expect(VoiceMatching.standard == calibrated)
    }
}
