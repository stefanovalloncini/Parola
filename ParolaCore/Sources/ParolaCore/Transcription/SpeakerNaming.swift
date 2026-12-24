import Foundation
@preconcurrency import SpeakerKit

/// The voices a diarizer heard, ready to be asked who speaks when.
struct HeardVoices {
    /// A voice with less speech than this, in seconds and as a share of all of it, is a piece of somebody else's: the diarizer often hears
    /// a second person for a moment in one who speaks alone.
    static let briefest: Double = 5
    static let briefestShare = 0.02

    /// The diarizer's number of each voice; nil for speech it could give nobody.
    let numbers: [Int?]
    private let spans: [(start: Double, end: Double, voice: Int)]
    /// The latest end among the spans up to each one: they are sorted by start but may overlap.
    private let reach: [Double]

    /// `foldsBrief` is off when the number of people was given, since each of them counts then.
    init(_ segments: [SpeakerSegment], foldsBrief: Bool = true) {
        var seconds: [Int?: Double] = [:]
        for segment in segments { seconds[segment.speaker.speakerId, default: 0] += Double(segment.endTime - segment.startTime) }
        let all = seconds.values.reduce(0, +)
        let lasting = seconds.filter { $0.value >= Self.briefest || $0.value >= Self.briefestShare * all }
        let kept = foldsBrief && !lasting.isEmpty ? lasting : seconds
        let numbers = kept.keys.sorted { ($0 ?? .max) < ($1 ?? .max) }
        let places = Dictionary(uniqueKeysWithValues: numbers.enumerated().map { ($1, $0) })
        self.init(numbers: numbers, spans: segments.compactMap { segment in
            places[segment.speaker.speakerId].map { (start: Double(segment.startTime), end: Double(segment.endTime), voice: $0) }
        })
    }

    init(numbers: [Int?], spans: [(start: Double, end: Double, voice: Int)]) {
        let spans = spans.sorted { $0.start < $1.start }
        var reach: [Double] = []
        reach.reserveCapacity(spans.count)
        for span in spans { reach.append(max(reach.last ?? -.infinity, span.end)) }
        self.numbers = numbers
        self.spans = spans
        self.reach = reach
    }

    var isEmpty: Bool { spans.isEmpty }

    /// Adds to `seconds` how long each voice is heard between two moments.
    func add(from start: Double, to end: Double, into seconds: inout [Double]) {
        var index = firstSpan(reaching: start)
        while index < spans.count, spans[index].start < end {
            seconds[spans[index].voice] += max(0, min(end, spans[index].end) - max(start, spans[index].start))
            index += 1
        }
    }

    func isHeard(from start: Double, to end: Double) -> Bool {
        let index = firstSpan(reaching: start)
        return index < spans.count && spans[index].start <= end
    }

    private func firstSpan(reaching time: Double) -> Int {
        var low = 0
        var high = reach.count
        while low < high {
            let middle = low + (high - low) / 2
            if reach[middle] >= time { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Says who speaks each word, reading the words in order. A name costs the seconds somebody else is heard under its words, and a change
/// of name costs little at the end of a sentence or in a pause and more in the middle of one; the cheapest reading wins. So a word nobody
/// was heard under goes with its neighbors, and a voice in the background doesn't cut a sentence in two.
enum SpeakerNaming {
    /// What a change of name costs, in seconds of somebody else's speech.
    static let changeInSentence = 0.7
    static let changeBetweenSentences = 0.1
    static let leastChange = 0.04
    /// How much each second of silence before a word takes off that.
    static let pauseRelief = 0.6
    /// A line with no voice this close, in seconds, is no one's: music, or words over silence.
    static let earshot = 2.0

    /// A word, or a piece of a line without word times.
    struct Unit: Equatable {
        let start: Double
        let end: Double
        let opensLine: Bool
        let endsSentence: Bool
    }

    /// The voice of each unit, as its place in `voices.numbers`.
    static func voices(of units: [Unit], among voices: HeardVoices) -> [Int] {
        let count = voices.numbers.count
        guard count > 1, !units.isEmpty else { return Array(repeating: 0, count: units.count) }
        var costs = Array(repeating: 0.0, count: count)
        var cameFrom = Array(repeating: 0, count: units.count * count)
        var heard = Array(repeating: 0.0, count: count)
        for (index, unit) in units.enumerated() {
            for voice in heard.indices { heard[voice] = 0 }
            voices.add(from: unit.start, to: max(unit.end, unit.start + 0.02), into: &heard)
            let all = heard.reduce(0, +)
            let cheapest = costs.indices.min { costs[$0] < costs[$1] } ?? 0
            let change = costs[cheapest] + (index == 0 ? 0 : changeCost(from: units[index - 1], to: unit))
            for voice in costs.indices {
                let stays = costs[voice] <= change
                cameFrom[index * count + voice] = stays ? voice : cheapest
                costs[voice] = (stays ? costs[voice] : change) + all - heard[voice]
            }
        }
        var voice = costs.indices.min { costs[$0] < costs[$1] } ?? 0
        var named = Array(repeating: 0, count: units.count)
        for index in units.indices.reversed() {
            named[index] = voice
            voice = cameFrom[index * count + voice]
        }
        return named
    }

    private static func changeCost(from last: Unit, to next: Unit) -> Double {
        let cost = last.endsSentence || next.opensLine ? changeBetweenSentences : changeInSentence
        return max(leastChange, cost - pauseRelief * max(0, next.start - last.end))
    }

    static func endsSentence(_ text: some StringProtocol) -> Bool {
        text.last { !"\"'\u{201D}\u{2019}\u{BB})]".contains($0) }.map { ".?!\u{2026}\u{3002}\u{FF1F}\u{FF01}".contains($0) } ?? false
    }

    /// Where a line without word times can be cut, each piece timed by its share of the text: at spaces, and after the full stops of
    /// scripts that write none.
    static func pieces(of segment: TranscriptSegment) -> [(range: Range<String.Index>, unit: Unit)] {
        let text = segment.text
        var found: [(range: Range<String.Index>, from: Int, to: Int)] = []
        var open: (index: String.Index, place: Int)?
        var place = 0
        for index in text.indices {
            let next = text.index(after: index)
            if text[index].isWhitespace {
                if let start = open { found.append((start.index..<index, start.place, place)) }
                open = nil
            } else {
                let start = open ?? (index, place)
                open = start
                if "\u{3002}\u{FF1F}\u{FF01}".contains(text[index]) {
                    found.append((start.index..<next, start.place, place + 1))
                    open = nil
                }
            }
            place += 1
        }
        if let start = open { found.append((start.index..<text.endIndex, start.place, place)) }
        let second = segment.duration / Double(max(1, place))
        return found.enumerated().map { position, piece in
            (piece.range, Unit(
                start: segment.start + second * Double(piece.from), end: segment.start + second * Double(piece.to),
                opensLine: position == 0, endsSentence: endsSentence(text[piece.range])
            ))
        }
    }
}

/// A line and where it can be cut: at its words when it has their times, else at pieces of its text.
struct CuttableLine {
    let segment: TranscriptSegment
    /// Empty for a line no voice is near.
    let units: [SpeakerNaming.Unit]
    private let ranges: [Range<String.Index>]

    init(_ segment: TranscriptSegment, near voices: HeardVoices) {
        self.segment = segment
        guard voices.isHeard(from: segment.start - SpeakerNaming.earshot, to: segment.end + SpeakerNaming.earshot) else {
            units = []
            ranges = []
            return
        }
        if let words = segment.words, !words.isEmpty {
            units = words.enumerated().map { index, word in
                SpeakerNaming.Unit(
                    start: word.start, end: word.end, opensLine: index == 0, endsSentence: SpeakerNaming.endsSentence(word.word)
                )
            }
            ranges = []
        } else {
            let pieces = SpeakerNaming.pieces(of: segment)
            units = pieces.map(\.unit)
            ranges = pieces.map(\.range)
        }
    }

    /// The line under one label for each of its units, cut where they change. The first part keeps the line's id.
    func parts(labels: [String?], nextID: inout Int) -> [TranscriptSegment] {
        guard let first = labels.first else { return [segment] }
        let cuts = [0] + labels.indices.dropFirst().filter { labels[$0] != labels[$0 - 1] } + [labels.count]
        guard cuts.count > 2 else { return [Self.named(segment, first)] }
        let parts = zip(cuts, cuts.dropFirst()).map { from, to in
            var part = segment
            if from > 0 {
                part.id = nextID
                part.paragraphBreak = nil
                nextID += 1
            }
            if let words = segment.words, !words.isEmpty {
                part.text = SegmentSurgery.text(ofWordsAt: Array(from..<to), in: segment)
                part.words = SegmentSurgery.reindex(Array(words[from..<to]), segmentID: part.id)
                part.start = words[from].start
                part.end = words[to - 1].end
            } else {
                let end = to < ranges.count ? ranges[to].lowerBound : segment.text.endIndex
                part.text = segment.text[ranges[from].lowerBound..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                part.start = from == 0 ? segment.start : units[from].start
                part.end = to < units.count ? units[to].start : segment.end
            }
            return Self.named(part, labels[from])
        }.filter { !$0.text.isEmpty }
        return parts.isEmpty ? [segment] : parts
    }

    private static func named(_ segment: TranscriptSegment, _ label: String?) -> TranscriptSegment {
        var named = segment
        named.speaker = label
        named.words = segment.words?.map { word in
            var word = word
            word.speaker = label
            return word
        }
        return named
    }
}
