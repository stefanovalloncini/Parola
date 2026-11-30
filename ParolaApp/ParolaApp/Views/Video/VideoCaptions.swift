import SwiftUI
import Observation
import ParolaCore

/// One caption: at most two lines cut from one transcript line, on screen from `start` until `end`.
struct CaptionCue: Equatable {
    var segmentID: TranscriptSegment.ID
    var start: Double
    var end: Double
    var text: String
}

enum CaptionCues {
    static let lineLength = 42
    /// How far into a pause the last caption stays up, so short breaths between lines don't flash the screen clear.
    static let pauseHold = 1.5

    /// The caption at `time`: the line that covers it, in translation when one is given for it.
    static func cue(at time: Double, in segments: [TranscriptSegment], hint: Int? = nil, translation: [Int: String]? = nil) -> CaptionCue? {
        guard time.isFinite, let index = lastStarted(at: time, in: segments, hint: hint) else { return nil }
        let segment = segments[index]
        guard time <= segment.end + pauseHold else { return nil }
        let pieces = cues(for: segment, translation: translation?[segment.id])
        return pieces.last { $0.start <= time } ?? pieces.first
    }

    /// The line's text cut into captions of two lines at most, each timed by its share of the line.
    static func cues(for segment: TranscriptSegment, translation: String? = nil) -> [CaptionCue] {
        let translated = translation.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let source = translated ?? segment.text
        let words = source.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let groups = groups(of: words, limit: 2 * lineLength)
        let wordTimes = translated == nil ? spokenStarts(segment, wordCount: words.count) : nil
        let span = max(0, segment.end - segment.start)
        let total = Double(words.joined(separator: " ").count)
        var cues: [CaptionCue] = []
        var wordsBefore = 0
        var charactersBefore = 0
        for group in groups {
            let start = wordTimes?[wordsBefore] ?? segment.start + span * Double(charactersBefore) / max(1, total)
            cues.append(CaptionCue(segmentID: segment.id, start: start, end: segment.end, text: twoLines(group)))
            wordsBefore += group.count
            charactersBefore += group.joined(separator: " ").count + 1
        }
        for i in cues.indices.dropLast() { cues[i].end = cues[i + 1].start }
        return cues
    }

    /// Words in runs of about equal length, none longer than `limit` characters unless a single word is.
    static func groups(of words: [String], limit: Int) -> [[String]] {
        let total = words.joined(separator: " ").count
        let count = max(1, Int((Double(total) / Double(limit)).rounded(.up)))
        let target = Double(total) / Double(count)
        var groups: [[String]] = [[]]
        var length = 0
        for word in words {
            let grown = length == 0 ? word.count : length + 1 + word.count
            if length > 0, grown > limit || (Double(length) >= target && groups.count < count) {
                groups.append([word])
                length = word.count
            } else {
                groups[groups.count - 1].append(word)
                length = grown
            }
        }
        return groups
    }

    /// One line when the words fit, else two of about equal length.
    static func twoLines(_ words: [String]) -> String {
        let joined = words.joined(separator: " ")
        guard joined.count > lineLength, words.count > 1 else { return joined }
        var best = 1
        var bestLongest = Int.max
        for cut in 1..<words.count {
            let longest = max(words[..<cut].joined(separator: " ").count, words[cut...].joined(separator: " ").count)
            if longest < bestLongest {
                best = cut
                bestLongest = longest
            }
        }
        return words[..<best].joined(separator: " ") + "\n" + words[best...].joined(separator: " ")
    }

    private static func spokenStarts(_ segment: TranscriptSegment, wordCount: Int) -> [Double]? {
        guard let words = segment.words, words.count == wordCount else { return nil }
        return words.map(\.start)
    }

    /// The last line to start at or before `time`, from `hint` when it still answers.
    private static func lastStarted(at time: Double, in segments: [TranscriptSegment], hint: Int?) -> Int? {
        if let hint, segments.indices.contains(hint), segments[hint].start <= time,
           hint + 1 == segments.count || segments[hint + 1].start > time {
            return hint
        }
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

/// Follows a player's clock outside SwiftUI and publishes a new caption only when the text on screen changes.
@MainActor
@Observable
final class CaptionFeed {
    private(set) var cue: CaptionCue?
    @ObservationIgnored private weak var playback: TranscriptPlayback?
    @ObservationIgnored private var translation: @MainActor () -> [Int: String]? = { nil }

    func attach(_ playback: TranscriptPlayback, translation: @escaping @MainActor () -> [Int: String]?) {
        detach()
        self.playback = playback
        self.translation = translation
        playback.watchClock(self) { [weak self] in self?.refresh() }
        refresh()
    }

    func detach() {
        playback?.unwatchClock(self)
        playback = nil
    }

    func refresh() {
        guard let playback else { return }
        let next = CaptionCues.cue(
            at: playback.watchedTime, in: playback.segments, hint: playback.currentSegmentIndex, translation: translation()
        )
        if next != cue { cue = next }
    }
}

enum VideoCaptionsSetting {
    static let key = "videoCaptionsShown"

    static func fontSize(forVideoWidth width: CGFloat) -> CGFloat {
        min(44, max(11, (width * 0.03).rounded()))
    }
}

/// The caption over a video, for as long as it is on screen: its own feed, which stops following the clock when it goes.
struct VideoCaptionLayer: View {
    let playback: TranscriptPlayback
    let translation: @MainActor () -> [Int: String]?
    let fontSize: CGFloat

    @State private var feed = CaptionFeed()

    var body: some View {
        VideoCaptionText(feed: feed, fontSize: fontSize)
            .onAppear { feed.attach(playback, translation: translation) }
            .onDisappear { feed.detach() }
    }
}

private struct VideoCaptionText: View {
    let feed: CaptionFeed
    let fontSize: CGFloat

    var body: some View {
        let cue = feed.cue
        Text(verbatim: cue?.text ?? " ")
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, (fontSize * 0.45).rounded())
            .padding(.vertical, (fontSize * 0.18).rounded())
            .background(RoundedRectangle(cornerRadius: fontSize * 0.25, style: .continuous).fill(.black.opacity(0.62)))
            .opacity(cue == nil ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .axLeaf("Video.Caption")
    }
}
