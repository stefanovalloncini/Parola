import Foundation

/// The bars a speaker has to clear to be named by voice (how similar to a known voice, how far ahead of the next
/// person, how much speech), how a voice sample is cut (stretches of `stretchSeconds`, at most `stretchCount`) and how
/// many samples a person keeps of each kind. Enrolment and matching build samples the same way, since the bars only
/// hold for samples made alike.
public struct VoiceMatching: Sendable, Hashable {
    public static let standard = VoiceMatching(
        threshold: 0.80, margin: 0.10, minimumSpeechSeconds: 8, stretchSeconds: 10, stretchCount: 3, samplesPerKind: 3
    )

    public var threshold: Float
    public var margin: Float
    public var minimumSpeechSeconds: Double
    public var stretchSeconds: Double
    public var stretchCount: Int
    public var samplesPerKind: Int

    public init(
        threshold: Float, margin: Float, minimumSpeechSeconds: Double, stretchSeconds: Double, stretchCount: Int,
        samplesPerKind: Int
    ) {
        self.threshold = threshold
        self.margin = margin
        self.minimumSpeechSeconds = minimumSpeechSeconds
        self.stretchSeconds = stretchSeconds
        self.stretchCount = stretchCount
        self.samplesPerKind = samplesPerKind
    }
}

/// A speaker in one transcript, heard through the speaker model, and where it was heard.
public struct VoiceCandidate: Sendable, Hashable {
    public var speaker: String
    public var embedding: [Float]
    public var seconds: Double
    public var source: VoiceSource

    public init(speaker: String, embedding: [Float], seconds: Double, source: VoiceSource = .file) {
        self.speaker = speaker
        self.embedding = embedding
        self.seconds = seconds
        self.source = source
    }
}

/// A speaker named by voice: the person and how similar the speaker sounded to them.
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
/// with the best similarity over that person's samples of the speaker's own kind (far side of a meeting or not), or
/// over all of them when the person has none of that kind, and each speaker is ranked against every person with a
/// voice. A speaker is named only when its best person clears the threshold, leads the second-best by the margin,
/// is not already in the entry, was not rejected for it, and is not the best person of another speaker who scores
/// higher; otherwise it gets nobody, never its next choice. `Unknown` and speakers with too little speech are never
/// named.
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
        let best = eligible.compactMap { candidate -> (speaker: String, person: UUID, score: Float, second: Float?)? in
            let ranked = voices.compactMap { person, samples -> (UUID, Float)? in
                let alike = samples.filter { $0.source.isFarSide == candidate.source.isFarSide }
                let scores = (alike.isEmpty ? samples : alike).compactMap { similarity(candidate.embedding, $0.embedding) }
                return scores.max().map { (person, $0) }
            }
            .sorted { $0.1 == $1.1 ? $0.0.uuidString < $1.0.uuidString : $0.1 > $1.1 }
            guard let top = ranked.first else { return nil }
            return (candidate.speaker, top.0, top.1, ranked.dropFirst().first?.1)
        }
        return best.compactMap { pick -> VoiceMatch? in
            guard pick.score >= settings.threshold,
                  pick.score - (pick.second ?? -1) >= settings.margin - marginTolerance,
                  !present.contains(pick.person), !rejected.contains(pick.person) else { return nil }
            let outscored = best.contains { $0.speaker != pick.speaker && $0.person == pick.person && $0.score >= pick.score }
            return outscored ? nil : VoiceMatch(speaker: pick.speaker, person: pick.person, similarity: pick.score)
        }
        .sorted { $0.speaker < $1.speaker }
    }

    /// Float rounding keeps a gap of exactly the margin a hair under it.
    static let marginTolerance: Float = 1e-5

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
        let value = dot / (normA.squareRoot() * normB.squareRoot())
        return value.isFinite ? value : nil
    }
}
