import Foundation
import Observation
import ParolaCore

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
            refreshHighlighting()
            scheduleRescan(startingOver: true)
        }
    }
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
    private(set) var isHighlighting = false
    private(set) var focusRequests = 0
    private(set) var replacementCount = 0

    @ObservationIgnored var transcript: Transcript? {
        didSet { if isOpen { scheduleRescan(startingOver: false) } }
    }
    @ObservationIgnored var onSelect: (@MainActor (TranscriptSegment.ID) -> Void)?
    @ObservationIgnored var onQueryScanned: (@MainActor (String) -> Void)?
    @ObservationIgnored private(set) var debounce: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var startsOver = false

    /// Runs the scan off the main actor; a test swaps it to hold one scan open.
    @ObservationIgnored var scanMatches: @Sendable (Transcript, String, Bool, Bool) async -> [TranscriptMatch] = {
        transcript, query, caseSensitive, wholeWords in
        await Task.detached { transcript.findMatches(query, caseSensitive: caseSensitive, wholeWords: wholeWords) }.value
    }

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    var currentMatch: TranscriptMatch? {
        matches.indices.contains(currentMatchIndex) ? matches[currentMatchIndex] : nil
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

    func toggle() {
        if isOpen { close() } else { isOpen = true }
    }

    /// The query belongs to the transcript it was typed against, so closing clears it with its matches.
    func close() {
        debounce?.cancel()
        debounce = nil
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

    private func selectCurrent() {
        if let match = currentMatch { onSelect?(match.segmentID) }
    }

    // MARK: - Scanning

    /// Scans now and drops the queued scan an edit's transcript change just made, so a Replace scans once.
    func rescanNow(selecting: Bool = false) {
        debounce?.cancel()
        debounce = nil
        guard isOpen, !query.isEmpty, let transcript else {
            install([], selecting: false)
            return
        }
        onQueryScanned?(query)
        install(transcript.findMatches(query, caseSensitive: caseSensitive, wholeWords: wholeWords), selecting: selecting)
    }

    /// A keystroke must not scan the whole transcript: the scan follows the typing by 150 ms.
    func scheduleRescan(startingOver: Bool) {
        if startingOver { startsOver = true }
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
        let index = startsOver ? 0 : min(currentMatchIndex, max(found.count - 1, 0))
        if currentMatchIndex != index { currentMatchIndex = index }
        if startsOver || selecting { selectCurrent() }
    }

    private func refreshHighlighting() {
        let highlighting = isOpen && !query.isEmpty
        if isHighlighting != highlighting { isHighlighting = highlighting }
    }
}
