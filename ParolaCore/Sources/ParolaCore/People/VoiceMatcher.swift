import Foundation

/// The bars a speaker has to clear to be named by voice (how similar to a known voice, how far ahead of the next
/// person, how much speech) and how a voice sample is cut: stretches of `stretchSeconds`, at most `stretchCount`.
/// Enrolment and matching build samples the same way, since the bars only hold for samples made alike.
public struct VoiceMatching: Sendable, Hashable {
    public static let standard = VoiceMatching(
        threshold: 0.80, margin: 0.10, minimumSpeechSeconds: 8, stretchSeconds: 10, stretchCount: 3
    )

    public var threshold: Float
    public var margin: Float
    public var minimumSpeechSeconds: Double
    public var stretchSeconds: Double
    public var stretchCount: Int

    public init(
        threshold: Float, margin: Float, minimumSpeechSeconds: Double, stretchSeconds: Double, stretchCount: Int
    ) {
        self.threshold = threshold
        self.margin = margin
        self.minimumSpeechSeconds = minimumSpeechSeconds
        self.stretchSeconds = stretchSeconds
        self.stretchCount = stretchCount
    }
}

/// A speaker in one transcript, heard through the speaker model.
public struct VoiceCandidate: Sendable, Hashable {
    public var speaker: String
    public var embedding: [Float]
    public var seconds: Double

    public init(speaker: String, embedding: [Float], seconds: Double) {
        self.speaker = speaker
        self.embedding = embedding
        self.seconds = seconds
    }
}

public struct VoiceMatch: Sendable, Hashable {
    public var speaker: String
    public var person: UUID
    public var similarity: Float

    public init(speaker: String, person: UUID, similarity: Float) {
        self.speaker = speaker
        self.person = person
        self.similarity = similarity
    }
}

/// Decides which speakers of one transcript are people Parola already knows by voice. A person scores a speaker
/// with the best similarity over that person's samples; a speaker is named only with enough speech, a score over
/// the threshold and a margin over every other person still open, and never as `Unknown`, as a person already in
/// the entry or as one the user rejected for it. Each person goes to at most one speaker, the closest first.
public enum VoiceMatcher {
    public static let unknownSpeaker = "Unknown"

    public static func match(
        _ candidates: [VoiceCandidate],
        against voices: [UUID: [VoiceSample]],
        present: Set<UUID> = [],
        rejected: Set<UUID> = [],
        settings: VoiceMatching = .standard
    ) -> [VoiceMatch] {
        let eligible = candidates.filter {
            $0.speaker != unknownSpeaker && $0.seconds >= settings.minimumSpeechSeconds && !$0.embedding.isEmpty
        }
        let people = voices.filter { !present.contains($0.key) && !rejected.contains($0.key) && !$0.value.isEmpty }
        var scores: [String: [UUID: Float]] = [:]
        for candidate in eligible {
            for (person, samples) in people {
                let best = samples.compactMap { similarity(candidate.embedding, $0.embedding) }.max()
                if let best { scores[candidate.speaker, default: [:]][person] = best }
            }
        }

        var matches: [VoiceMatch] = []
        var openSpeakers = Set(eligible.map(\.speaker))
        var openPeople = Set(people.keys)
        while true {
            var pick: VoiceMatch?
            for speaker in openSpeakers.sorted() {
                let ranked = (scores[speaker] ?? [:])
                    .filter { openPeople.contains($0.key) }
                    .sorted { $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value > $1.value }
                guard let best = ranked.first, best.value >= settings.threshold else { continue }
                if ranked.count > 1, best.value - ranked[1].value < settings.margin { continue }
                if best.value > (pick?.similarity ?? -.infinity) {
                    pick = VoiceMatch(speaker: speaker, person: best.key, similarity: best.value)
                }
            }
            guard let pick else { break }
            matches.append(pick)
            openSpeakers.remove(pick.speaker)
            openPeople.remove(pick.person)
        }
        return matches
    }

    /// Cosine similarity, nil when the two can't be compared.
    static func similarity(_ a: [Float], _ b: [Float]) -> Float? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for index in a.indices {
            dot += a[index] * b[index]
            normA += a[index] * a[index]
            normB += b[index] * b[index]
        }
        guard normA > 0, normB > 0 else { return nil }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }
}
