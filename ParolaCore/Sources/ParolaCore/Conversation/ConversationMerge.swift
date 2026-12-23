import Foundation

/// One transcript per track, folded into the conversation's one transcript.
enum ConversationMerge {
    struct Part: Sendable {
        let speaker: String
        let transcript: Transcript
    }

    /// In dB, how far below its own speaking level a window sits, and how much nearer its own the other track is, to read as its voice.
    static let leakMargin: Double = 8
    /// The share of a segment's windows with sound in them that another track has to lead for the segment to read as its voice.
    static let leakShare = 0.6
    /// Where among a track's windows inside its own lines its speaking level sits: the loud part, since lines that leaked in read lower.
    static let speakingPercentile = 0.9
    /// How much of a segment that track's own lines have to cover: it has to be speaking there too.
    static let leakCover = 0.5
    /// In dB, how much louder in raw level another track has to be for a window not to count toward this track's speaking level.
    static let drownedMargin: Double = 10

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
        var merged = Transcript(
            segments: segments,
            language: language,
            modelName: parts.first?.transcript.modelName ?? "",
            durationSeconds: parts.compactMap(\.transcript.durationSeconds).max(),
            transcriptionSeconds: parts.contains { $0.transcript.transcriptionSeconds != nil }
                ? parts.compactMap(\.transcript.transcriptionSeconds).reduce(0, +) : nil,
            languageDetection: speaking?.transcript.languageDetection,
            hasUnsureTrack: parts.contains { $0.transcript.skippedAudio != nil || $0.transcript.languageDetection?.isAssumed == true } ? true : nil
        )
        merged.isLanguageConfirmed = parts.contains { $0.transcript.isLanguageConfirmed == false } ? false : nil
        return merged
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

    /// Whether `covering` says every one of `text`'s words in the same order, with case, punctuation and apostrophes set aside.
    static func repeats(_ text: String, in covering: [String]) -> Bool {
        let said = words(text)
        return inOrder(said, words(covering.joined(separator: " "))) == said.count
    }

    static func words(_ text: String) -> [String] {
        var words: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            guard let word else { return }
            words.append(word.lowercased().filter { !"'\u{2019}\u{02BC}".contains($0) })
        }
        return words
    }

    /// How many of `words` `other` holds in the same order.
    private static func inOrder(_ words: [String], _ other: [String]) -> Int {
        var previous = [Int](repeating: 0, count: other.count + 1)
        for word in words {
            var current = [Int](repeating: 0, count: other.count + 1)
            for (index, candidate) in other.enumerated() {
                current[index + 1] = word == candidate ? previous[index] + 1 : max(previous[index + 1], current[index])
            }
            previous = current
        }
        return previous[other.count]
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

/// Which segments are another microphone's voice: led by another track against its own speaking level, and said in its lines.
struct LeakRule {
    let parts: [ConversationMerge.Part]
    let levels: TrackLevels
    /// Each track's speaking level in dBFS; nil for a track with no sound inside its lines.
    let speaking: [Double?]
    /// For each track's segments, the tracks that are clearly nearer their own speaking level through most of it.
    private let leaders: [[Set<Int>]]
    /// Each track's segments that no track leads, in order: the only ones that can cover another's.
    private let own: [[TranscriptSegment]]

    init(parts: [ConversationMerge.Part], levels: TrackLevels) {
        self.parts = parts
        self.levels = levels
        let speaking = parts.indices.map { Self.speakingLevel(of: parts[$0].transcript.segments, in: $0, levels: levels) }
        self.speaking = speaking
        let leaders = parts.indices.map { track in
            parts[track].transcript.segments.map { Self.leaders(of: $0, on: track, among: parts.indices, levels: levels, speaking: speaking) }
        }
        self.leaders = leaders
        own = parts.indices.map { track in
            zip(parts[track].transcript.segments, leaders[track]).filter { $0.1.isEmpty }.map(\.0)
        }
    }

    /// A high level among the windows inside the track's lines that no other track drowns, or among all of them when every one is.
    static func speakingLevel(of segments: [TranscriptSegment], in track: Int, levels: TrackLevels) -> Double? {
        let decibels = { (track: Int, window: Int) in SpeakerSideAttribution.decibels(levels.tracks[track][window]) }
        let sounding = segments
            .flatMap { levels.windows(from: $0.start, to: $0.end) }
            .filter { decibels(track, $0) >= SpeakerSideAttribution.floor }
        let clear = sounding.filter { window in
            !levels.tracks.indices.contains { $0 != track && decibels($0, window) - decibels(track, window) >= ConversationMerge.drownedMargin }
        }
        let heard = (clear.isEmpty ? sounding : clear).map { decibels(track, $0) }.sorted()
        guard !heard.isEmpty else { return nil }
        return heard[Int((Double(heard.count - 1) * ConversationMerge.speakingPercentile).rounded())]
    }

    /// Led through most of its sound by a track whose own lines cover it and say all its words; a led line never vouches.
    func isLeak(track: Int, index: Int) -> Bool {
        let segment = parts[track].transcript.segments[index]
        return leaders[track][index].contains { other in
            let covering = own[other].filter { $0.start < segment.end && $0.end > segment.start }
            return ConversationMerge.covered(segment, by: covering) >= ConversationMerge.leakCover
                && ConversationMerge.repeats(segment.text, in: covering.map(\.text))
        }
    }

    /// A speaker talking at their usual level is never led, however loud the other microphone is, whatever the gains.
    private static func leaders(
        of segment: TranscriptSegment, on track: Int, among tracks: Range<Int>, levels: TrackLevels, speaking: [Double?]
    ) -> Set<Int> {
        let windows = levels.windows(from: segment.start, to: segment.end)
        guard !windows.isEmpty, let ownLevel = speaking[track] else { return [] }
        return Set(tracks.filter { other in
            guard other != track, let otherLevel = speaking[other] else { return false }
            var sounding = 0
            var led = 0
            for window in windows {
                let own = SpeakerSideAttribution.decibels(levels.tracks[track][window])
                let theirs = SpeakerSideAttribution.decibels(levels.tracks[other][window])
                guard max(own, theirs) >= SpeakerSideAttribution.floor else { continue }
                sounding += 1
                let below = own - ownLevel
                if below <= -ConversationMerge.leakMargin, (theirs - otherLevel) - below >= ConversationMerge.leakMargin { led += 1 }
            }
            return sounding > 0 && Double(led) >= ConversationMerge.leakShare * Double(sounding)
        })
    }
}
