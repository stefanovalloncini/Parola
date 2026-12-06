import Foundation
import Observation
import ParolaCore

/// A place for Find to start: the word to look for and the transcript segment it was seen in.
struct FindTarget: Equatable, Sendable {
    var query: String
    var segmentIndex: Int
    var seconds: Double
    /// Which of the segment's matches to start on; 0 is the first.
    var occurrence = 0

    /// The index quantizes a boundary to hundredths, so a segment can start a few milliseconds past the time the row shows.
    private static let timeTolerance = 0.005

    /// The row shows the hit's time, so the time picks the segment. `segmentIndex` is a position in
    /// an array the index built rather than the one `load` handed the app, so it stands only where
    /// its segment carries that time; a hit past the end of the transcript picks nothing at all.
    static func segmentID(segmentIndex: Int, seconds: Double, in segments: [TranscriptSegment]) -> TranscriptSegment.ID? {
        if segments.indices.contains(segmentIndex), abs(segments[segmentIndex].start - seconds) <= timeTolerance {
            return segments[segmentIndex].id
        }
        guard let last = segments.last, seconds <= last.end + timeTolerance else { return nil }
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start <= seconds + timeTolerance { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? segments[low - 1].id : nil
    }

    func segmentID(in segments: [TranscriptSegment]) -> TranscriptSegment.ID? {
        Self.segmentID(segmentIndex: segmentIndex, seconds: seconds, in: segments)
    }
}

/// One window's Find: its query and options, the matches over its transcript, and the match the reader is on.
@MainActor
@Observable
final class TranscriptFinder {
    var isOpen = false {
        didSet { refreshHighlighting() }
    }
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            pendingTarget = nil
            refreshHighlighting()
            scheduleRescan(startingOver: true)
        }
    }
    /// The Aa toggle: exact matching for case and accents together.
    var caseSensitive = false {
        didSet { if caseSensitive != oldValue { scheduleRescan(startingOver: true) } }
    }
    var wholeWords = false {
        didSet { if wholeWords != oldValue { scheduleRescan(startingOver: true) } }
    }
    var replacement = ""
    var currentMatchIndex = 0
    private(set) var matches: [TranscriptMatch] = [] {
        didSet {
            matchesBySegment = Dictionary(grouping: matches, by: \.segmentID)
            if hasMatches != !matches.isEmpty { hasMatches = !matches.isEmpty }
        }
    }
    private(set) var matchesBySegment: [TranscriptSegment.ID: [TranscriptMatch]] = [:]
    private(set) var hasMatches = false
    /// Each match's place in the transcript as a fraction of its text, in match order, for the scrollbar marks.
    private(set) var markFractions: [Double] = []
    /// Each match's time in the recording, in match order, for the scrubber's ticks; nil where its segment has no usable time.
    private(set) var matchTimes: [Double?] = []
    private(set) var isHighlighting = false
    private(set) var focusRequests = 0
    private(set) var replacementCount = 0

    @ObservationIgnored var transcript: Transcript? {
        didSet { if isOpen { scheduleRescan(startingOver: false) } }
    }
    @ObservationIgnored var onSelect: (@MainActor (TranscriptSegment.ID) -> Void)?
    @ObservationIgnored var onQueryScanned: (@MainActor (String) -> Void)?
    @ObservationIgnored var beforeScan: (@MainActor () -> Void)?
    @ObservationIgnored private(set) var debounce: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var startsOver = false
    @ObservationIgnored private var pendingTarget: FindTarget?
    @ObservationIgnored private var spots: [TranscriptSegment.ID: SegmentSpot] = [:]
    @ObservationIgnored private var totalCharacters = 1

    private struct SegmentSpot {
        var position: Int
        var start: Double
        var characterOffset: Int
    }

    /// Runs the scan off the main actor; a test swaps it to hold one scan open.
    @ObservationIgnored var scanMatches: @Sendable (Transcript, String, Bool, Bool) async -> [TranscriptMatch] = {
        transcript, query, caseSensitive, wholeWords in
        await Task.detached { TranscriptFinder.scan(transcript, query, caseSensitive: caseSensitive, wholeWords: wholeWords) }.value
    }

    nonisolated static func scan(_ transcript: Transcript, _ query: String, caseSensitive: Bool, wholeWords: Bool) -> [TranscriptMatch] {
        transcript.findMatches(query, caseSensitive: caseSensitive, wholeWords: wholeWords, foldingAccents: !caseSensitive)
    }

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    var currentMatch: TranscriptMatch? {
        matches.indices.contains(currentMatchIndex) ? matches[currentMatchIndex] : nil
    }

    /// Where the current match's segment starts in the recording, for the count's time.
    var currentMatchTime: Double? {
        currentMatch.flatMap { spots[$0.segmentID]?.start }
    }

    func matches(in segmentID: TranscriptSegment.ID) -> [TranscriptMatch] {
        matchesBySegment[segmentID] ?? []
    }

    // MARK: - Opening and closing

    func open() {
        isOpen = true
    }

    /// What Edit › Find… does: open the bar, or put the caret back in it.
    func begin() {
        isOpen = true
        focusRequests &+= 1
    }

    /// Opens Find on `target.query` and lands on the match at `target`, not the first one.
    func open(at target: FindTarget) {
        isOpen = true
        if query != target.query { query = target.query }
        pendingTarget = target
        scheduleRescan(startingOver: true)
    }

    func toggle() {
        if isOpen { close() } else { isOpen = true }
    }

    /// The query belongs to the transcript it was typed against, so closing clears it with its matches.
    func close() {
        debounce?.cancel()
        debounce = nil
        pendingTarget = nil
        isOpen = false
        query = ""
        matches = []
        currentMatchIndex = 0
    }

    func noteReplacement() {
        replacementCount &+= 1
    }

    func cancelPendingScan() {
        debounce?.cancel()
        debounce = nil
    }

    // MARK: - Stepping

    func next() {
        guard !matches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % matches.count
        selectCurrent()
    }

    func previous() {
        guard !matches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + matches.count) % matches.count
        selectCurrent()
    }

    func select(matchAt index: Int) {
        guard matches.indices.contains(index) else { return }
        currentMatchIndex = index
        selectCurrent()
    }

    private func selectCurrent() {
        if let match = currentMatch { onSelect?(match.segmentID) }
    }

    // MARK: - Scanning

    /// Scans now and drops the queued scan an edit's transcript change just made, so a Replace scans once.
    func rescanNow(selecting: Bool = false) {
        beforeScan?()
        debounce?.cancel()
        debounce = nil
        guard isOpen, !query.isEmpty, let transcript else {
            install([], selecting: false)
            return
        }
        onQueryScanned?(query)
        install(Self.scan(transcript, query, caseSensitive: caseSensitive, wholeWords: wholeWords), selecting: selecting)
    }

    /// A keystroke must not scan the whole transcript: the scan follows the typing by 150 ms.
    func scheduleRescan(startingOver: Bool) {
        if startingOver { startsOver = true }
        beforeScan?()
        debounce?.cancel()
        debounce = nil
        guard isOpen, !query.isEmpty, let transcript else {
            install([], selecting: false)
            return
        }
        let query = query
        let caseSensitive = caseSensitive
        let wholeWords = wholeWords
        let scan = scanMatches
        let clock = clock
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150), clock: clock)
            guard !Task.isCancelled else { return }
            self?.onQueryScanned?(query)
            let found = await scan(transcript, query, caseSensitive, wholeWords)
            guard !Task.isCancelled else { return }
            self?.install(found, selecting: false)
        }
    }

    /// A new query starts at its first match even when a transcript change's scan supersedes the query's own.
    private func install(_ found: [TranscriptMatch], selecting: Bool) {
        let startsOver = startsOver
        self.startsOver = false
        if matches != found { matches = found }
        refreshSpots()
        var index = startsOver ? 0 : min(currentMatchIndex, max(found.count - 1, 0))
        var shouldSelect = startsOver || selecting
        if transcript != nil, let target = pendingTarget {
            pendingTarget = nil
            if !found.isEmpty {
                index = startIndex(for: target, in: found)
                shouldSelect = true
            }
        }
        if currentMatchIndex != index { currentMatchIndex = index }
        if shouldSelect { selectCurrent() }
    }

    /// The target's segment holds the match when it can; else the first match after it.
    private func startIndex(for target: FindTarget, in found: [TranscriptMatch]) -> Int {
        guard let segments = transcript?.segments, let id = target.segmentID(in: segments), let spot = spots[id] else { return 0 }
        let first = found.firstIndex { match in
            guard let other = spots[match.segmentID] else { return false }
            return other.position >= spot.position
        } ?? found.count - 1
        guard found[first].segmentID == id else { return first }
        let run = found[first...].prefix { $0.segmentID == id }.count
        return first + min(max(target.occurrence, 0), run - 1)
    }

    private func refreshSpots() {
        var built: [TranscriptSegment.ID: SegmentSpot] = [:]
        var offset = 0
        for (position, segment) in (transcript?.segments ?? []).enumerated() {
            built[segment.id] = SegmentSpot(position: position, start: segment.start, characterOffset: offset)
            offset += segment.text.utf16.count
        }
        spots = built
        totalCharacters = max(offset, 1)
        let fractions = matches.map { match in
            Double((built[match.segmentID]?.characterOffset ?? 0) + match.range.lowerBound) / Double(totalCharacters)
        }
        if markFractions != fractions { markFractions = fractions }
        let segments = transcript?.segments ?? []
        var times = [Double?](repeating: nil, count: matches.count)
        var indicesBySegment: [TranscriptSegment.ID: [Int]] = [:]
        for (index, match) in matches.enumerated() { indicesBySegment[match.segmentID, default: []].append(index) }
        for (id, indices) in indicesBySegment {
            guard let spot = built[id] else { continue }
            let found = Self.matchTimes(offsets: indices.map { matches[$0].range.lowerBound }, in: segments[spot.position])
            for (index, time) in zip(indices, found) { times[index] = time }
        }
        if matchTimes != times { matchTimes = times }
    }

    /// Where matches at `offsets` (UTF-16, in the segment's text) are heard: each one's word start when the text splits
    /// into as many words as the timings hold, else its share of the words or, without timings, of the segment's span.
    nonisolated static func matchTimes(offsets: [Int], in segment: TranscriptSegment) -> [Double?] {
        guard segment.end > segment.start else { return offsets.map { _ in nil } }
        let length = segment.text.utf16.count
        func share(_ offset: Int) -> Double {
            length > 0 ? Double(min(max(offset, 0), length)) / Double(length) : 0
        }
        guard let words = segment.words, !words.isEmpty else {
            return offsets.map { segment.start + share($0) * (segment.end - segment.start) }
        }
        let starts = tokenStarts(in: segment.text)
        guard starts.count == words.count else {
            return offsets.map { words[min(Int(share($0) * Double(words.count)), words.count - 1)].start }
        }
        return offsets.map { offset in
            var low = 0
            var high = starts.count
            while low < high {
                let mid = (low + high) / 2
                if starts[mid] <= offset { low = mid + 1 } else { high = mid }
            }
            return words[max(low - 1, 0)].start
        }
    }

    private nonisolated static func tokenStarts(in text: String) -> [Int] {
        var starts: [Int] = []
        var inToken = false
        for (position, unit) in text.utf16.enumerated() {
            let space = isSpace(unit)
            if !space, !inToken { starts.append(position) }
            inToken = !space
        }
        return starts
    }

    private nonisolated static func isSpace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }

    private func refreshHighlighting() {
        let highlighting = isOpen && !query.isEmpty
        if isHighlighting != highlighting { isHighlighting = highlighting }
    }
}
