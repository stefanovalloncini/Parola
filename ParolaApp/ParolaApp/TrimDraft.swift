import Foundation
import ParolaCore

/// What the Trim Audio sheet has picked: the start, the end and the cuts in between, in seconds of the recording as it is.
struct TrimDraft: Equatable {
    struct Cut: Identifiable, Equatable {
        let id: Int
        var from: Double
        var to: Double
    }

    /// What a drag, a typed time or Space acts on.
    enum Edge: Hashable {
        case start, end
        case cutFrom(Int), cutTo(Int)
    }

    struct Word: Equatable {
        let start: Double
        let end: Double
        let text: String
    }

    static let snapDistance = 0.4
    static let speechPadding = 0.5
    static let newCutSeconds = 2.0
    static let contextWords = 5

    let duration: Double
    private(set) var start = 0.0
    private(set) var end: Double
    private(set) var cuts: [Cut] = []
    private var nextCutID = 0
    /// Every timed word, in order; a line without word times counts as one word.
    let words: [Word]
    private let lines: [TranscriptSegment]
    /// For a recording with a picture: the cuts land on the picture's ticks, as the trim will put them.
    let frames: VideoFrames?

    init(duration: Double, transcript: Transcript?, frames: VideoFrames? = nil) {
        self.duration = max(0, duration)
        self.frames = frames
        end = self.duration
        lines = (transcript?.segments ?? []).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        words = lines.flatMap { line -> [Word] in
            guard let timed = line.words, !timed.isEmpty else {
                return [Word(start: line.start, end: max(line.start, line.end), text: line.text)]
            }
            return timed.map { Word(start: $0.start, end: max($0.start, $0.end), text: $0.word) }
        }
        .sorted { $0.start < $1.start }
    }

    // MARK: - What it removes

    /// The parts that go: before the start, after the end, and each cut.
    var removed: [Range<Double>] {
        var out: [Range<Double>] = []
        if start > 0 { out.append(0..<start) }
        out += cuts.compactMap { $0.from < $0.to ? $0.from..<$0.to : nil }
        if end < duration { out.append(end..<duration) }
        return out
    }

    func plan(sampleRate: Double) -> TrimPlan? {
        TrimPlan(removing: frames?.onTicks(removed, length: duration) ?? removed, duration: duration, sampleRate: sampleRate)
    }

    /// Something would be cut and at least a second would be left.
    var removesSomething: Bool {
        plan(sampleRate: 48_000) != nil
    }

    // MARK: - Changing it

    func time(of edge: Edge) -> Double? {
        switch edge {
        case .start: start
        case .end: end
        case .cutFrom(let id): cuts.first { $0.id == id }?.from
        case .cutTo(let id): cuts.first { $0.id == id }?.to
        }
    }

    /// A dragged edge snaps to the nearest gap between words; a typed time is taken as it is.
    mutating func set(_ edge: Edge, to time: Double, snapping: Bool) {
        let clamped = min(max(0, time.isFinite ? time : 0), duration)
        let value = snapping ? snapped(clamped) : clamped
        switch edge {
        case .start: start = min(value, end)
        case .end: end = max(value, start)
        case .cutFrom(let id):
            guard let index = cuts.firstIndex(where: { $0.id == id }) else { return }
            cuts[index].from = min(value, cuts[index].to)
        case .cutTo(let id):
            guard let index = cuts.firstIndex(where: { $0.id == id }) else { return }
            cuts[index].to = max(value, cuts[index].from)
        }
    }

    /// A new cut of a couple of seconds in the middle of what is kept, or around `time`.
    @discardableResult
    mutating func addCut(around time: Double? = nil) -> Int {
        let center = time ?? (start + end) / 2
        let half = min(Self.newCutSeconds, max(0, end - start)) / 2
        let from = max(start, center - half)
        return add(from..<min(end, from + 2 * half))
    }

    @discardableResult
    private mutating func add(_ range: Range<Double>) -> Int {
        let id = nextCutID
        nextCutID += 1
        cuts.append(Cut(id: id, from: range.lowerBound, to: range.upperBound))
        cuts.sort { $0.from < $1.from }
        return id
    }

    mutating func removeCut(_ id: Int) {
        cuts.removeAll { $0.id == id }
    }

    /// Keeps from half a second before the first word to half a second after the last.
    mutating func trimToSpeech() {
        guard let first = words.first, let last = words.max(by: { $0.end < $1.end }) else { return }
        start = max(0, first.start - Self.speechPadding)
        end = min(duration, max(start, last.end + Self.speechPadding))
    }

    /// One cut per run of adjacent selected lines, from midway to the line before to midway to the line after.
    mutating func addCuts(forLines ids: Set<TranscriptSegment.ID>) {
        var index = 0
        while index < lines.count {
            guard ids.contains(lines[index].id) else {
                index += 1
                continue
            }
            var last = index
            while last + 1 < lines.count, ids.contains(lines[last + 1].id) { last += 1 }
            let first = lines[index]
            let final = lines[last]
            let from = index > 0 ? (lines[index - 1].end + first.start) / 2 : 0
            let to = last + 1 < lines.count ? (final.end + lines[last + 1].start) / 2 : duration
            let range = max(0, min(from, first.start))..<min(duration, max(to, final.end))
            if range.lowerBound < range.upperBound { add(range) }
            index = last + 1
        }
    }

    // MARK: - Words around an edge

    /// The nearest gap between words within ``snapDistance``: a time inside a word moves to that word's nearer edge.
    func snapped(_ time: Double) -> Double {
        guard let word = words.first(where: { $0.start < time && time < $0.end }) else { return time }
        let nearer = time - word.start <= word.end - time ? word.start : word.end
        return abs(nearer - time) <= Self.snapDistance ? nearer : time
    }

    /// The words just before `time` and just after it, for the line under the strip.
    func context(at time: Double, count: Int = TrimDraft.contextWords) -> (before: String, after: String) {
        let before = words.filter { ($0.start + $0.end) / 2 < time }.suffix(count).map(\.text)
        let after = words.filter { ($0.start + $0.end) / 2 >= time }.prefix(count).map(\.text)
        return (Self.join(before), Self.join(after))
    }

    private static func join(_ tokens: [String]) -> String {
        tokens.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - Typed times

    /// `m:ss.s`, or `h:mm:ss.s` from the hour on.
    static func fieldText(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10).rounded())
        let hours = tenths / 36_000
        let minutes = tenths / 600 % 60
        let rest = Double(tenths % 600) / 10
        if hours > 0 { return String(format: "%d:%02d:%04.1f", hours, minutes, rest) }
        return String(format: "%d:%04.1f", minutes, rest)
    }

    static func parse(_ text: String) -> Double? {
        Format.parseClockTimestamp(text)
    }
}

/// The sheet's lines about what a trim takes with it.
enum TrimSheetCopy {
    static func impact(_ impact: TrimImpact, bundle: Bundle = .main) -> String {
        let removed = impact.removedSeconds.rounded() < 1
            ? String(localized: "less than a second", bundle: bundle) : AppFormat.elapsed(impact.removedSeconds.rounded())
        let total = AppFormat.elapsed(impact.duration.rounded())
        var items: [String] = []
        if impact.lines > 0 {
            items.append(impact.lines == 1
                ? String(localized: "1 line", bundle: bundle)
                : String(localized: "\(impact.lines) lines", bundle: bundle))
        }
        if impact.flags > 0 {
            items.append(impact.flags == 1
                ? String(localized: "1 flag", bundle: bundle)
                : String(localized: "\(impact.flags) flags", bundle: bundle))
        }
        if impact.takeNotes > 0 { items.append(String(localized: "\(impact.takeNotes) notes", bundle: bundle)) }
        if impact.chapters > 0 {
            items.append(impact.chapters == 1
                ? String(localized: "1 chapter", bundle: bundle)
                : String(localized: "\(impact.chapters) chapters", bundle: bundle))
        }
        guard !items.isEmpty else { return String(localized: "Removes \(removed) of \(total).", bundle: bundle) }
        let list = list(items, bundle: bundle)
        return String(localized: "Removes \(removed) of \(total), with \(list).", bundle: bundle)
    }

    /// Nil when nothing written from the words would change.
    static func stale(_ parts: [TrimStalePart], bundle: Bundle = .main) -> String? {
        guard !parts.isEmpty else { return nil }
        let names = parts.map { part in
            switch part {
            case .summary: String(localized: "summary", bundle: bundle)
            case .actionItems: String(localized: "action items", bundle: bundle)
            case .chat: String(localized: "chat", bundle: bundle)
            }
        }
        let list = list(names, bundle: bundle)
        return String(localized: "Kept and marked as written before the trim: \(list).", bundle: bundle)
    }

    static func original(days: Int, bundle: Bundle = .main) -> String {
        String(localized: "The original recording moves to Recently Deleted and stays there for \(days) days.", bundle: bundle)
    }

    /// With the size of what moves, for a recording with a picture.
    static func original(days: Int, bytes: Int64?, bundle: Bundle = .main) -> String {
        guard let bytes else { return original(days: days, bundle: bundle) }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "The original recording (\(size)) moves to Recently Deleted and stays there for \(days) days.", bundle: bundle)
    }

    static func reencoding(bundle: Bundle = .main) -> String {
        String(localized: "The picture is encoded again, which can take several minutes for an hour of video.", bundle: bundle)
    }

    static let timeLeftAfter = 5.0

    static func progress(_ fraction: Double, bundle: Bundle = .main) -> String {
        String(localized: "Trimming… \(AppFormat.percent(fraction))", bundle: bundle)
    }

    /// Once `timeLeftAfter` has gone by, with the time left at the rate so far.
    static func progress(_ fraction: Double, elapsed: Double, bundle: Bundle = .main) -> String {
        guard elapsed >= timeLeftAfter, fraction > 0, fraction < 1 else { return progress(fraction, bundle: bundle) }
        let percent = AppFormat.percent(fraction)
        let left = elapsed * (1 - fraction) / fraction
        guard left >= 60 else { return String(localized: "Trimming… \(percent) · less than a minute left", bundle: bundle) }
        let minutes = Int((left / 60).rounded())
        return String(localized: "Trimming… \(percent) · about \(minutes) min left", bundle: bundle)
    }

    private static func list(_ items: [String], bundle: Bundle) -> String {
        let formatter = ListFormatter()
        formatter.locale = Locale(identifier: bundle.preferredLocalizations.first ?? "en")
        return formatter.string(from: items) ?? items.joined(separator: ", ")
    }
}
