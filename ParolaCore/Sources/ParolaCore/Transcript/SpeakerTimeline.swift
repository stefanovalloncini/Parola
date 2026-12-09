import Foundation

/// One stretch of a recording given to one speaker.
public struct SpeakerSpan: Hashable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// Who speaks when, as spans in time order that never overlap. One speaker's lines join across short pauses; where two
/// people talk at once, the one who started later holds the stretch until they stop, and the other one resumes after.
public enum SpeakerTimeline {
    /// A pause shorter than this between one speaker's lines stays inside their span.
    public static let joiningPause: Double = 1

    /// Empty unless the spans show at least two speakers. A line with no speaker is nobody's, and a line with no length is left out.
    public static func spans(of segments: [TranscriptSegment]) -> [SpeakerSpan] {
        var lines: [String: [SpeakerSpan]] = [:]
        for segment in segments {
            guard let speaker = segment.speaker, !speaker.isEmpty, segment.start.isFinite, segment.end.isFinite else { continue }
            let start = max(0, segment.start)
            guard segment.end > start else { continue }
            lines[speaker, default: []].append(SpeakerSpan(speaker: speaker, start: start, end: segment.end))
        }
        guard lines.count >= 2 else { return [] }
        let laid = lay(lines.values.flatMap(joined).sorted(by: laidBefore))
        return Set(laid.map(\.speaker)).count >= 2 ? laid : []
    }

    /// The spans as a track `points` wide shows `duration` seconds of them: cut to the recording, those under a point left
    /// out, and one speaker's neighbours less than a point apart joined into one. Where every turn is under a point, as in
    /// a long meeting, each point-wide stretch that two or more turns fill at least half of goes to whoever talks most in it.
    public static func drawn(_ spans: [SpeakerSpan], duration: Double, points: Double) -> [SpeakerSpan] {
        guard duration > 0, duration.isFinite, points >= 1, points.isFinite else { return [] }
        let point = duration / points
        var kept: [SpeakerSpan] = []
        for span in spans {
            let start = max(0, span.start)
            let end = min(duration, span.end)
            guard end - start >= point else { continue }
            if let last = kept.last, last.speaker == span.speaker, start - last.end < point {
                kept[kept.count - 1].end = end
            } else {
                kept.append(SpeakerSpan(speaker: span.speaker, start: start, end: end))
            }
        }
        let busy = busyColumns(spans, clear: kept, duration: duration, count: Int(points))
        guard !busy.isEmpty else { return kept }
        let column = duration / Double(Int(points))
        var drawn: [SpeakerSpan] = []
        for span in (kept + busy).sorted(by: { $0.start < $1.start }) {
            if let last = drawn.last, last.speaker == span.speaker, span.start - last.end < column {
                drawn[drawn.count - 1].end = max(last.end, span.end)
            } else {
                drawn.append(span)
            }
        }
        return drawn
    }

    /// The speaker of the span that holds `time`, or nil in a gap; `spans` in the order `spans(of:)` gives them.
    public static func speaker(at time: Double, in spans: [SpeakerSpan]) -> String? {
        var low = 0
        var high = spans.count
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time <= spans[low - 1].end else { return nil }
        return spans[low - 1].speaker
    }

    /// The point-wide columns no span in `clear` reaches where two or more turns fill half the column, each given to whoever talks most in it.
    private static func busyColumns(_ spans: [SpeakerSpan], clear: [SpeakerSpan], duration: Double, count: Int) -> [SpeakerSpan] {
        let column = duration / Double(count)
        var busy: [SpeakerSpan] = []
        var first = 0
        var reached = 0
        for index in 0..<count {
            let low = Double(index) * column
            let high = index + 1 == count ? duration : Double(index + 1) * column
            while reached < clear.count, clear[reached].end <= low { reached += 1 }
            if reached < clear.count, clear[reached].start < high { continue }
            while first < spans.count, spans[first].end <= low { first += 1 }
            var talk: [String: Double] = [:]
            var turns = 0
            var next = first
            while next < spans.count, spans[next].start < high {
                let overlap = min(high, spans[next].end) - max(low, spans[next].start)
                if overlap > 0 {
                    talk[spans[next].speaker, default: 0] += overlap
                    turns += 1
                }
                next += 1
            }
            guard turns >= 2, talk.values.reduce(0, +) * 2 >= high - low,
                  let lead = talk.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key else { continue }
            if let last = busy.last, last.speaker == lead, last.end == low {
                busy[busy.count - 1].end = high
            } else {
                busy.append(SpeakerSpan(speaker: lead, start: low, end: high))
            }
        }
        return busy
    }

    private static func joined(_ lines: [SpeakerSpan]) -> [SpeakerSpan] {
        var joined: [SpeakerSpan] = []
        for line in lines.sorted(by: { $0.start < $1.start }) {
            if let last = joined.last, line.start - last.end < joiningPause {
                joined[joined.count - 1].end = max(last.end, line.end)
            } else {
                joined.append(line)
            }
        }
        return joined
    }

    /// Later starts go on top; of two that start together, the shorter, so both show.
    private static func laidBefore(_ a: SpeakerSpan, _ b: SpeakerSpan) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end > b.end }
        return a.speaker < b.speaker
    }

    private static func lay(_ spans: [SpeakerSpan]) -> [SpeakerSpan] {
        var laid: [SpeakerSpan] = []
        for span in spans {
            var resumed: [SpeakerSpan] = []
            while let last = laid.last, last.end > span.start {
                laid.removeLast()
                if last.end > span.end {
                    resumed.insert(SpeakerSpan(speaker: last.speaker, start: max(last.start, span.end), end: last.end), at: 0)
                }
                if last.start < span.start {
                    laid.append(SpeakerSpan(speaker: last.speaker, start: last.start, end: span.start))
                    break
                }
            }
            laid.append(span)
            laid.append(contentsOf: resumed)
        }
        return laid
    }
}
