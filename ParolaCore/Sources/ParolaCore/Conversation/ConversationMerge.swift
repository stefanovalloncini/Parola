import Foundation

/// One transcript per track, folded into the conversation's one transcript.
enum ConversationMerge {
    struct Part: Sendable {
        let speaker: String
        let transcript: Transcript
    }

    /// How much louder another microphone has to be over a whole segment, in decibels, before the segment counts as that
    /// voice leaking into this one. A voice in the next chair usually reaches a microphone 15 dB or more down; two people
    /// talking over each other each stay loudest on their own.
    static let leakMargin: Double = 10
    /// How much of a segment the louder track's own segments have to cover: it has to be speaking there too.
    static let leakCover = 0.5

    /// Every track's segments in one list by start time, each under its track's speaker, words and timings as they were.
    /// With `levels`, one track for each part on the same windows, a segment another track drowns out where it speaks
    /// too is left out as that voice leaking in; anything less clear is kept.
    static func merge(_ parts: [Part], levels: TrackLevels?) -> Transcript {
        let kept = parts.indices.flatMap { track in
            parts[track].transcript.segments.enumerated().compactMap { index, segment -> (track: Int, index: Int, segment: TranscriptSegment)? in
                if let levels, leaks(segment, from: track, parts: parts, levels: levels) { return nil }
                return (track, index, segment)
            }
        }
        let ordered = kept.sorted { ($0.segment.start, $0.track, $0.index) < ($1.segment.start, $1.track, $1.index) }
        let segments = ordered.enumerated().map { id, item in
            labelled(item.segment, id: id, speaker: parts[item.track].speaker)
        }
        return Transcript(
            segments: segments,
            language: spokenLanguage(parts),
            modelName: parts.first?.transcript.modelName ?? "",
            durationSeconds: parts.compactMap(\.transcript.durationSeconds).max(),
            transcriptionSeconds: parts.contains { $0.transcript.transcriptionSeconds != nil }
                ? parts.compactMap(\.transcript.transcriptionSeconds).reduce(0, +) : nil
        )
    }

    private static func labelled(_ segment: TranscriptSegment, id: Int, speaker: String) -> TranscriptSegment {
        var labelled = segment
        labelled.id = id
        labelled.speaker = speaker
        labelled.words = segment.words?.enumerated().map { index, word in
            var renumbered = word
            renumbered.id = "\(id)-\(index)"
            if renumbered.speaker != nil { renumbered.speaker = speaker }
            return renumbered
        }
        return labelled
    }

    /// Whether another track is over the floor and `leakMargin` louder across the whole segment, and speaking for at least
    /// `leakCover` of it.
    static func leaks(_ segment: TranscriptSegment, from track: Int, parts: [Part], levels: TrackLevels) -> Bool {
        let windows = levels.windows(from: segment.start, to: segment.end)
        guard levels.tracks.count == parts.count, !windows.isEmpty, segment.end > segment.start else { return false }
        return parts.indices.contains { other in
            other != track
                && covered(segment, by: parts[other].transcript.segments) >= leakCover
                && SpeakerSideAttribution.dominates(
                    levels.tracks[other][windows], over: levels.tracks[track][windows], by: leakMargin
                )
        }
    }

    /// The share of `segment`'s span that the others' spans cover, counting an overlap between them once.
    static func covered(_ segment: TranscriptSegment, by others: [TranscriptSegment]) -> Double {
        let spans = others
            .map { (max($0.start, segment.start), min($0.end, segment.end)) }
            .filter { $0.0 < $0.1 }
            .sorted { $0.0 < $1.0 }
        var total = 0.0
        var reached = segment.start
        for (start, end) in spans where end > reached {
            total += end - max(start, reached)
            reached = end
        }
        return total / (segment.end - segment.start)
    }

    /// The language most of the speaking time was in, since each track may have been detected on its own.
    private static func spokenLanguage(_ parts: [Part]) -> String {
        var seconds: [String: Double] = [:]
        for part in parts {
            seconds[part.transcript.language, default: 0] += part.transcript.segments.reduce(0) { $0 + $1.duration }
        }
        let first = parts.first?.transcript.language ?? ""
        return seconds.max { ($0.value, $0.key == first ? 1 : 0) < ($1.value, $1.key == first ? 1 : 0) }?.key ?? first
    }
}
