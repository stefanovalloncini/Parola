import Foundation

/// One transcript per track, folded into the conversation's one transcript.
enum ConversationMerge {
    struct Part: Sendable {
        let speaker: String
        let transcript: Transcript
    }

    /// How much louder another microphone has to be in a window, in dB: a voice in the next chair usually arrives 15 dB down or more.
    static let leakMargin: Double = 10
    /// The share of a segment's windows with sound in them that another track has to lead for the segment to read as its voice.
    static let leakShare = 0.6
    /// How much of a segment that track's own lines have to cover: it has to be speaking there too.
    static let leakCover = 0.5

    /// Every track's segments by start time under its speaker; with `levels`, one track per part, leaked voices are left out.
    static func merge(_ parts: [Part], levels: TrackLevels?) -> Transcript {
        let leaks = levels.flatMap { $0.tracks.count == parts.count ? LeakRule(parts: parts, levels: $0) : nil }
        let kept = parts.indices.flatMap { track in
            parts[track].transcript.segments.indices.compactMap { index -> (track: Int, index: Int, segment: TranscriptSegment)? in
                if leaks?.isLeak(track: track, index: index) == true { return nil }
                return (track, index, parts[track].transcript.segments[index])
            }
        }
        let ordered = kept.sorted { ($0.segment.start, $0.track, $0.index) < ($1.segment.start, $1.track, $1.index) }
        let segments = ordered.enumerated().map { id, item in
            labelled(item.segment, id: id, speaker: parts[item.track].speaker)
        }
        let language = spokenLanguage(parts)
        let speaking = parts.filter { $0.transcript.language == language }.max { speakingTime($0) < speakingTime($1) }
        return Transcript(
            segments: segments,
            language: language,
            modelName: parts.first?.transcript.modelName ?? "",
            durationSeconds: parts.compactMap(\.transcript.durationSeconds).max(),
            transcriptionSeconds: parts.contains { $0.transcript.transcriptionSeconds != nil }
                ? parts.compactMap(\.transcript.transcriptionSeconds).reduce(0, +) : nil,
            languageDetection: speaking?.transcript.languageDetection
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

    /// The share of `segment`'s span that the others' spans cover, counting an overlap between them once.
    static func covered(_ segment: TranscriptSegment, by others: [TranscriptSegment]) -> Double {
        guard segment.end > segment.start else { return 0 }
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

    private static func speakingTime(_ part: Part) -> Double {
        part.transcript.segments.reduce(0) { $0 + $1.duration }
    }

    /// The language most of the speaking time was in, since each track may have been detected on its own.
    private static func spokenLanguage(_ parts: [Part]) -> String {
        var seconds: [String: Double] = [:]
        for part in parts { seconds[part.transcript.language, default: 0] += speakingTime(part) }
        let first = parts.first?.transcript.language ?? ""
        return seconds.max { ($0.value, $0.key == first ? 1 : 0) < ($1.value, $1.key == first ? 1 : 0) }?.key ?? first
    }
}

/// Which segments are another microphone's voice, judged window by window so a short loud sound never outweighs a line.
struct LeakRule {
    let parts: [ConversationMerge.Part]
    let levels: TrackLevels
    /// For each track's segments, the tracks that are clearly louder through most of it.
    private let leaders: [[Set<Int>]]

    init(parts: [ConversationMerge.Part], levels: TrackLevels) {
        self.parts = parts
        self.levels = levels
        leaders = parts.indices.map { track in
            parts[track].transcript.segments.map { Self.leaders(of: $0, on: track, among: parts.indices, levels: levels) }
        }
    }

    /// Led through most of its sound by a track whose own lines cover it; a line that is itself led never counts as its own.
    func isLeak(track: Int, index: Int) -> Bool {
        let segment = parts[track].transcript.segments[index]
        return leaders[track][index].contains { other in
            let own = parts[other].transcript.segments.indices.filter { leaders[other][$0].isEmpty }
            return ConversationMerge.covered(segment, by: own.map { parts[other].transcript.segments[$0] }) >= ConversationMerge.leakCover
        }
    }

    private static func leaders(of segment: TranscriptSegment, on track: Int, among tracks: Range<Int>, levels: TrackLevels) -> Set<Int> {
        let windows = levels.windows(from: segment.start, to: segment.end)
        guard !windows.isEmpty else { return [] }
        return Set(tracks.filter { other in
            guard other != track else { return false }
            var sounding = 0
            var led = 0
            for window in windows {
                let own = SpeakerSideAttribution.decibels(levels.tracks[track][window])
                let theirs = SpeakerSideAttribution.decibels(levels.tracks[other][window])
                guard max(own, theirs) >= SpeakerSideAttribution.floor else { continue }
                sounding += 1
                if theirs - own >= ConversationMerge.leakMargin { led += 1 }
            }
            return sounding > 0 && Double(led) >= ConversationMerge.leakShare * Double(sounding)
        })
    }
}
