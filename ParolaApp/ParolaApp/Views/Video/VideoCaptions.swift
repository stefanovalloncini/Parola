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
    static func cue(
        at time: Double, in segments: [TranscriptSegment], hint: Int? = nil, translation: [Int: String]? = nil, speakerNames: Bool = false
    ) -> CaptionCue? {
        guard time.isFinite, let index = lastStarted(at: time, in: segments, hint: hint) else { return nil }
        let segment = segments[index]
        guard time <= segment.end + pauseHold else { return nil }
        let name = speakerNames ? newSpeaker(at: index, in: segments) : nil
        let pieces = cues(for: segment, translation: translation?[segment.id], speakerName: name)
        return pieces.last { $0.start <= time } ?? pieces.first
    }

    /// Names go on captions only where Paragraphs shows them too: with two speakers or more.
    static func hasSeveralSpeakers(_ segments: [TranscriptSegment]) -> Bool {
        var seen = Set<String>()
        for segment in segments {
            guard let name = TranscriptParagraphRule.speakerLabel(for: segment.speaker) else { continue }
            seen.insert(name)
            if seen.count > 1 { return true }
        }
        return false
    }

    /// The speaker's name when it differs from the line before's.
    static func newSpeaker(at index: Int, in segments: [TranscriptSegment]) -> String? {
        guard let name = TranscriptParagraphRule.speakerLabel(for: segments[index].speaker) else { return nil }
        let previous = index > 0 ? TranscriptParagraphRule.speakerLabel(for: segments[index - 1].speaker) : nil
        return name == previous ? nil : name
    }

    /// The line's text cut into captions of two lines at most, each timed by its share of the line; a name opens the first.
    static func cues(for segment: TranscriptSegment, translation: String? = nil, speakerName: String? = nil) -> [CaptionCue] {
        let translated = translation.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let source = translated ?? segment.text
        let words = source.split(whereSeparator: \.isWhitespace).map(String.init)
        var tokens = tokens(of: words)
        guard !tokens.isEmpty else { return [] }
        var wordTimes = translated == nil && tokens.count == words.count ? spokenStarts(segment, wordCount: words.count) : nil
        if let speakerName {
            tokens.insert(Token(text: speakerName + ":"), at: 0)
            wordTimes = wordTimes.map { [segment.start] + $0 }
        }
        let groups = groups(of: tokens, limit: 2 * lineLength)
        let span = max(0, segment.end - segment.start)
        let total = Double(width(joined(tokens)))
        var cues: [CaptionCue] = []
        var tokensBefore = 0
        var widthBefore = 0
        for group in groups {
            let start = wordTimes?[tokensBefore] ?? segment.start + span * Double(widthBefore) / max(1, total)
            cues.append(CaptionCue(segmentID: segment.id, start: start, end: segment.end, text: twoLines(group)))
            tokensBefore += group.count
            widthBefore += width(joined(group)) + 1
        }
        for i in cues.indices.dropLast() { cues[i].end = cues[i + 1].start }
        return cues
    }

    /// A piece of a caption; a glued one follows the piece before it with no space, as the characters of a line written without spaces do.
    struct Token: Equatable {
        var text: String
        var glued = false
    }

    /// Words as tokens; a word too long for a line, as a Japanese or Chinese line is, splits into its characters.
    static func tokens(of words: [String]) -> [Token] {
        words.flatMap { word -> [Token] in
            guard width(word) > lineLength else { return [Token(text: word)] }
            return word.enumerated().map { Token(text: String($1), glued: $0 > 0) }
        }
    }

    static func joined<C: Collection>(_ tokens: C) -> String where C.Element == Token {
        var out = ""
        for token in tokens {
            if !out.isEmpty, !token.glued { out += " " }
            out += token.text
        }
        return out
    }

    /// Columns the text takes on screen: two for a wide East Asian character, one for anything else.
    static func width(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { sum, scalar in
            switch scalar.value {
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
                sum + 2
            default:
                sum + 1
            }
        }
    }

    /// Tokens in runs of about equal width, none wider than `limit` unless a single token is.
    static func groups(of tokens: [Token], limit: Int) -> [[Token]] {
        let total = width(joined(tokens))
        let count = max(1, Int((Double(total) / Double(limit)).rounded(.up)))
        let target = Double(total) / Double(count)
        var groups: [[Token]] = [[]]
        var length = 0
        for token in tokens {
            let added = width(token.text)
            let grown = length == 0 ? added : length + (token.glued ? 0 : 1) + added
            if length > 0, grown > limit || (Double(length) >= target && groups.count < count) {
                groups.append([Token(text: token.text)])
                length = added
            } else {
                groups[groups.count - 1].append(token)
                length = grown
            }
        }
        return groups
    }

    /// One line when the tokens fit, else two of about equal width.
    static func twoLines(_ tokens: [Token]) -> String {
        let whole = joined(tokens)
        guard width(whole) > lineLength, tokens.count > 1 else { return whole }
        var best = 1
        var bestWidest = Int.max
        for cut in 1..<tokens.count {
            let widest = max(width(joined(tokens[..<cut])), width(joined(tokens[cut...])))
            if widest < bestWidest {
                best = cut
                bestWidest = widest
            }
        }
        var rest = Array(tokens[best...])
        rest[0].glued = false
        return joined(tokens[..<best]) + "\n" + joined(rest)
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
    @ObservationIgnored var speakerNames = false
    @ObservationIgnored private var voices: (segmentCount: Int, several: Bool)?

    func attach(_ playback: TranscriptPlayback, translation: @escaping @MainActor () -> [Int: String]?) {
        detach()
        voices = nil
        self.playback = playback
        self.translation = translation
        playback.watchClock(self) { [weak self] in self?.refresh() }
        refresh()
    }

    func detach() {
        playback?.unwatchClock(self)
        playback = nil
    }

    private func hasSeveralSpeakers(_ segments: [TranscriptSegment]) -> Bool {
        if let voices, voices.segmentCount == segments.count { return voices.several }
        let several = CaptionCues.hasSeveralSpeakers(segments)
        voices = (segments.count, several)
        return several
    }

    func refresh() {
        guard let playback else { return }
        let next = CaptionCues.cue(
            at: playback.watchedTime, in: playback.segments, hint: playback.currentSegmentIndex, translation: translation(),
            speakerNames: speakerNames && hasSeveralSpeakers(playback.segments)
        )
        if next != cue { cue = next }
    }
}

enum VideoCaptionSize: String, CaseIterable, Sendable {
    case small, medium, large

    var scale: CGFloat {
        switch self {
        case .small: 0.8
        case .medium: 1
        case .large: 1.3
        }
    }
}

enum VideoCaptionsSetting {
    static let key = "videoCaptionsShown"
    static let sizeKey = SettingKey.videoCaptionSize.rawValue
    static let speakerNamesKey = SettingKey.videoCaptionSpeakerNames.rawValue

    static func fontSize(forVideoWidth width: CGFloat, size: VideoCaptionSize = .medium) -> CGFloat {
        (min(44, max(11, (width * 0.03).rounded())) * size.scale).rounded()
    }
}

/// The caption control's options, which its right-click menu and Settings show.
struct VideoCaptionOptions: View {
    @AppStorage(VideoCaptionsSetting.sizeKey, store: DefaultsStore.current) private var size = VideoCaptionSize.medium
    @AppStorage(VideoCaptionsSetting.speakerNamesKey, store: DefaultsStore.current) private var speakerNames = false

    var body: some View {
        Picker("Caption Size", selection: $size) {
            Text("Small").tag(VideoCaptionSize.small)
            Text("Medium").tag(VideoCaptionSize.medium)
            Text("Large").tag(VideoCaptionSize.large)
        }
        .pickerStyle(.inline)
        .axLeaf("Video.Picker.CaptionSize")
        Toggle("Show Speaker Names", isOn: $speakerNames)
            .axLeaf("Video.Toggle.CaptionSpeakerNames")
    }
}

/// The caption over a video, for as long as it is on screen: its own feed, which stops following the clock when it goes.
struct VideoCaptionLayer: View {
    let playback: TranscriptPlayback
    let translation: @MainActor () -> [Int: String]?
    let videoWidth: CGFloat

    @AppStorage(VideoCaptionsSetting.sizeKey, store: DefaultsStore.current) private var size = VideoCaptionSize.medium
    @AppStorage(VideoCaptionsSetting.speakerNamesKey, store: DefaultsStore.current) private var speakerNames = false
    @State private var feed = CaptionFeed()

    var body: some View {
        VideoCaptionText(feed: feed, fontSize: VideoCaptionsSetting.fontSize(forVideoWidth: videoWidth, size: size))
            .onAppear {
                feed.speakerNames = speakerNames
                feed.attach(playback, translation: translation)
            }
            .onChange(of: speakerNames) { _, shown in
                feed.speakerNames = shown
                feed.refresh()
            }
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
