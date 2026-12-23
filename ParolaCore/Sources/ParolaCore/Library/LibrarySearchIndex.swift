import Foundation
import NaturalLanguage
import os

/// The snapshot directory assumes a single writer per library; two processes writing it concurrently degrade to a rebuild on the next launch, never to corruption.
public actor LibrarySearchIndex {
    public struct Highlight: Sendable, Equatable {
        public let start: Int
        public let length: Int

        public init(start: Int, length: Int) {
            self.start = start
            self.length = length
        }
    }

    /// Where a segment's text starts inside the joined transcript, and when it is spoken.
    public struct SegmentBoundary: Sendable, Equatable {
        public let textOffset: Int
        public let seconds: Double

        public init(textOffset: Int, seconds: Double) {
            self.textOffset = textOffset
            self.seconds = seconds
        }
    }

    public struct Match: Sendable, Equatable {
        /// The earliest place in the transcript body where any of the query's terms occurs.
        public struct FirstHit: Sendable, Equatable {
            public let seconds: Double
            /// A position in the blank-dropped segment list `LibraryStore.load` returns, not in the raw `transcript.json`.
            public let segmentIndex: Int
            public let textOffset: Int

            public init(seconds: Double, segmentIndex: Int, textOffset: Int) {
                self.seconds = seconds
                self.segmentIndex = segmentIndex
                self.textOffset = textOffset
            }
        }

        public let entryID: String
        /// The distinct plain words and quoted phrases the entry matched.
        public let score: Int
        /// How many times the query's terms occur in everything indexed for the entry, title included.
        public let matchCount: Int
        public let snippet: String
        public let highlights: [Highlight]
        /// nil when the entry matched on its title, summary or speakers alone.
        public let firstHit: FirstHit?
        /// True when the title holds every word and phrase of the query.
        public let titleMatch: Bool
        /// Where the query's terms stand in the title, in characters.
        public let titleHighlights: [Highlight]
        /// True when the entry matched only some of the query's words, because no entry matched all of them.
        public let isPartial: Bool

        public init(
            entryID: String,
            score: Int,
            matchCount: Int = 0,
            snippet: String,
            highlights: [Highlight] = [],
            firstHit: FirstHit? = nil,
            titleMatch: Bool = false,
            titleHighlights: [Highlight] = [],
            isPartial: Bool = false
        ) {
            self.entryID = entryID
            self.score = score
            self.matchCount = matchCount
            self.snippet = snippet
            self.highlights = highlights
            self.firstHit = firstHit
            self.titleMatch = titleMatch
            self.titleHighlights = titleHighlights
            self.isPartial = isPartial
        }
    }

    /// Every indexed entry's opening, and the generation that names this set of them.
    public struct Excerpts: Sendable, Equatable {
        public let generation: Int
        public let byEntry: [String: String]
    }

    struct RebuildEntry: Sendable {
        let id: String
        let title: String
        let text: String
        let auxiliaryText: String
        let boundaries: [SegmentBoundary]
        let fingerprint: String

        init(
            id: String,
            title: String,
            text: String,
            auxiliaryText: String = "",
            boundaries: [SegmentBoundary] = [],
            fingerprint: String = ""
        ) {
            self.id = id
            self.title = title
            self.text = text
            self.auxiliaryText = auxiliaryText
            self.boundaries = boundaries
            self.fingerprint = fingerprint
        }
    }

    /// Where a query's terms first land in an entry's body, and how much of it the term covers.
    private struct Hit {
        let offset: Int
        let length: Int
    }

    /// One pass over the text answers both "how many" and "where first", so the tokens are hashed once.
    private struct Tally {
        var count = 0
        var offset = LibrarySearchIndex.noOffset

        mutating func add(at bodyOffset: Int) {
            count += 1
            if offset == LibrarySearchIndex.noOffset { offset = bodyOffset }
        }
    }

    private struct IndexedEntry: Sendable {
        let title: String
        /// Vocabulary ids in the order of their words, which is also the order of `counts` and `offsets`.
        var tokens: [UInt32]
        let counts: [UInt32]
        /// Parallel to `tokens`: where the token first occurs in the body, `noOffset` for title-only tokens.
        let offsets: [Int32]
        let boundaryOffsets: [Int32]
        let boundaryCentiseconds: [UInt32]
        let fingerprint: String
        /// Cut from the body when the entry is indexed; nil when the body has nothing to quote.
        let excerpt: String?
        /// What the body file must hold; a file that differs is not this entry's body.
        let bodyBytes: Int
        let bodyHash: UInt64
        /// Names this installed state, so a snippet built across a suspension can tell the entry moved.
        var revision = 0
    }

    /// The authority on what the snapshot holds: an entry file with no row here is ignored and pruned.
    private struct Manifest: Codable, Sendable {
        let version: Int
        let entries: [String: String]
    }

    /// `entry` arrives without token ids; `words` are its tokens in order and take their ids when the entry is installed.
    private struct PreparedEntry: Sendable {
        let id: String
        let entry: IndexedEntry
        let words: [String]
        let body: String
    }

    /// A body the index holds until its file has landed; a reader never writes, so it keeps what it is given.
    private struct PendingBody: Sendable {
        let text: String
        let sequence: Int
    }

    private struct BodyWrite: Sendable {
        let id: String
        let text: String
        let sequence: Int
    }

    /// Entries by id, each held in a dense slot whose number the postings use; a removed entry's slot is reused.
    private struct EntryTable: Sendable {
        private var ordinals: [String: UInt32] = [:]
        private var slots: [IndexedEntry?] = []
        private var ids: [String] = []
        private var freeSlots: [UInt32] = []

        var count: Int { ordinals.count }
        var isEmpty: Bool { ordinals.isEmpty }
        var keys: Dictionary<String, UInt32>.Keys { ordinals.keys }
        var slotCount: Int { slots.count }

        subscript(id: String) -> IndexedEntry? {
            get { ordinals[id].flatMap { slots[Int($0)] } }
            set {
                if let newValue {
                    insert(newValue, for: id)
                } else {
                    removeValue(forKey: id)
                }
            }
        }

        func entry(at ordinal: UInt32) -> IndexedEntry? { slots[Int(ordinal)] }
        func ordinal(of id: String) -> UInt32? { ordinals[id] }
        func id(at ordinal: UInt32) -> String { ids[Int(ordinal)] }

        mutating func reserveCapacity(_ capacity: Int) {
            ordinals.reserveCapacity(capacity)
            slots.reserveCapacity(capacity)
            ids.reserveCapacity(capacity)
        }

        @discardableResult
        mutating func insert(_ entry: IndexedEntry, for id: String) -> UInt32 {
            if let existing = ordinals[id] {
                slots[Int(existing)] = entry
                return existing
            }
            let ordinal: UInt32
            if let reused = freeSlots.popLast() {
                ordinal = reused
                slots[Int(reused)] = entry
                ids[Int(reused)] = id
            } else {
                ordinal = UInt32(slots.count)
                slots.append(entry)
                ids.append(id)
            }
            ordinals[id] = ordinal
            return ordinal
        }

        @discardableResult
        mutating func removeValue(forKey id: String) -> (entry: IndexedEntry, ordinal: UInt32)? {
            guard let ordinal = ordinals.removeValue(forKey: id), let entry = slots[Int(ordinal)] else { return nil }
            slots[Int(ordinal)] = nil
            ids[Int(ordinal)] = ""
            freeSlots.append(ordinal)
            return (entry, ordinal)
        }

        mutating func removeAll() {
            ordinals.removeAll()
            slots.removeAll()
            ids.removeAll()
            freeSlots.removeAll()
        }

        var fingerprints: [String: String] {
            Dictionary(uniqueKeysWithValues: ordinals.map { ($0.key, slots[Int($0.value)]?.fingerprint ?? "") })
        }

        var excerpts: [String: String] {
            var out: [String: String] = [:]
            for (id, ordinal) in ordinals {
                if let excerpt = slots[Int(ordinal)]?.excerpt { out[id] = excerpt }
            }
            return out
        }
    }

    /// Ordinals in ascending order, so a posting list is found or placed by bisection.
    enum Postings {
        static func insert(_ ordinal: UInt32, into list: inout [UInt32]) {
            guard let last = list.last, last >= ordinal else {
                list.append(ordinal)
                return
            }
            let position = lowerBound(of: ordinal, in: list)
            if position < list.count, list[position] == ordinal { return }
            list.insert(ordinal, at: position)
        }

        @discardableResult
        static func remove(_ ordinal: UInt32, from list: inout [UInt32]) -> Bool {
            let position = lowerBound(of: ordinal, in: list)
            guard position < list.count, list[position] == ordinal else { return false }
            list.remove(at: position)
            return true
        }

        static func lowerBound(of ordinal: UInt32, in list: [UInt32]) -> Int {
            var low = 0
            var high = list.count
            while low < high {
                let mid = (low + high) / 2
                if list[mid] < ordinal { low = mid + 1 } else { high = mid }
            }
            return low
        }
    }

    /// Every distinct token once, with the entries that hold it; a token no entry holds gives its id back.
    struct Vocabulary: Sendable {
        private(set) var words: [String] = []
        private(set) var postings: [[UInt32]] = []
        private var ids: [String: UInt32] = [:]
        private var freeIDs: [UInt32] = []

        var liveIDs: Dictionary<String, UInt32>.Values { ids.values }

        func id(of word: String) -> UInt32? { ids[word] }

        mutating func intern(_ word: String) -> (id: UInt32, isNew: Bool) {
            if let existing = ids[word] { return (existing, false) }
            let id: UInt32
            if let reused = freeIDs.popLast() {
                id = reused
                words[Int(reused)] = word
            } else {
                id = UInt32(words.count)
                words.append(word)
                postings.append([])
            }
            ids[word] = id
            return (id, true)
        }

        mutating func reservePostings(_ capacity: Int, for id: UInt32) {
            postings[Int(id)].reserveCapacity(capacity)
        }

        mutating func appendAscending(_ ordinal: UInt32, to id: UInt32) {
            if postings[Int(id)].last != ordinal { postings[Int(id)].append(ordinal) }
        }

        mutating func insert(_ ordinal: UInt32, into id: UInt32) {
            Postings.insert(ordinal, into: &postings[Int(id)])
        }

        /// True when the token left the vocabulary because no entry holds it any more.
        mutating func remove(_ ordinal: UInt32, from id: UInt32) -> Bool {
            guard Postings.remove(ordinal, from: &postings[Int(id)]), postings[Int(id)].isEmpty else { return false }
            postings[Int(id)] = []
            ids.removeValue(forKey: words[Int(id)])
            words[Int(id)] = ""
            freeIDs.append(id)
            return true
        }

        mutating func removeAll() {
            words.removeAll()
            postings.removeAll()
            ids.removeAll()
            freeIDs.removeAll()
        }
    }

    /// The index tokens that carry accents, found under the form without them: "café" under "cafe".
    private struct AccentIndex: Sendable {
        let byFolded: [String: [UInt32]]
        let sorted: [(folded: String, id: UInt32)]

        init(vocabulary: Vocabulary) {
            var byFolded: [String: [UInt32]] = [:]
            let words = vocabulary.words
            for id in vocabulary.liveIDs {
                let plain = LibrarySearchIndex.folded(words[Int(id)])
                if plain != words[Int(id)] { byFolded[plain, default: []].append(id) }
            }
            self.byFolded = byFolded
            self.sorted = byFolded.flatMap { folded, ids in ids.map { (folded, $0) } }.sorted { $0.folded < $1.folded }
        }

        /// The accented tokens whose unaccented form starts with `prefix`; they sort together, so the walk starts at the first and stops at the last.
        func ids(withFoldedPrefix prefix: String) -> [UInt32] {
            var low = 0
            var high = sorted.count
            while low < high {
                let mid = (low + high) / 2
                if sorted[mid].folded < prefix { low = mid + 1 } else { high = mid }
            }
            var ids: [UInt32] = []
            while low < sorted.count, sorted[low].folded.hasPrefix(prefix) {
                ids.append(sorted[low].id)
                low += 1
            }
            return ids
        }
    }

    private struct LoadedState: Sendable {
        let entries: EntryTable
        let vocabulary: Vocabulary
    }

    private enum LoadOutcome: Sendable {
        case loaded(LoadedState)
        case staleDiscarded
        case missing
    }

    private struct LoadResult: Sendable {
        let outcome: LoadOutcome
        let legacySnapshotPresent: Bool
    }

    private enum RebuildNeed: Sendable {
        case none
        case staleSnapshot
        case absentSnapshot
    }

    private struct SnapshotWrite: Sendable {
        let entries: [SnapshotEntry]
        let bodies: [BodyWrite]
        let manifest: Manifest
        let generation: Int
        let removesLegacySnapshot: Bool
    }

    private enum WriteOutcome: Sendable {
        case written
        case superseded
        case failed(any Error)
    }

    private struct WriteResult: Sendable {
        let encoded: Int
        let outcome: WriteOutcome
    }

    // v12: one file per entry under `entries/` and its body under `bodies/`, listed by `manifest.json`; older snapshots are discarded and rebuilt.
    // v13: an imported file's own name joins the auxiliary text.
    private static let snapshotVersion = 13
    private static let noOffset = -1
    /// The length a library row quotes; excerpts are cut once, at index time, to this.
    public static let excerptLength = 240

    private var entries = EntryTable()
    private var vocabulary = Vocabulary()
    private var excerptsByEntry: [String: String] = [:]
    private var excerptsGeneration = 0
    private var dirtyEntryIDs: Set<String> = []
    private var dirtyBodyIDs: Set<String> = []
    private var pendingBodies: [String: PendingBody] = [:]
    private var bodySequence = 0
    private var revisionCounter = 0
    private var indexTickets: [String: Int] = [:]
    private var inFlightIndexes: [Int: Task<Void, Never>] = [:]
    private var pendingFingerprints: [String: String] = [:]
    private var unsoundBodies: Set<String> = []
    private var ticketCounter = 0
    private var sortedTokenIDs: [UInt32]? {
        didSet { if sortedTokenIDs == nil { accentedTokens = nil } }
    }
    private var accentedTokens: AccentIndex?
    private var isLoaded = false
    private var isDirty = false
    private var legacySnapshotPresent = false
    private var rebuildNeed: RebuildNeed = .none
    private var snapshotWriteFailing = false
    private var failedWriteStreak = 0
    private static let longestRetryDelay = Duration.seconds(30)
    private static let snippetBatch = 64
    /// Started by the first call that needs the index, so a process that never searches never decodes the snapshot.
    private var loadTask: Task<LoadResult, Never>?
    /// The snapshot manifest's date when this index last read it, and the ids that manifest listed.
    private var snapshotStamp: Date?
    private var snapshotListed: Set<String> = []
    private let indexDirectory: URL
    /// False for a reader: the index lives in memory and the snapshot on disk stays the owner's.
    private let persists: Bool
    private let saveDebounce: Duration
    private let clock: any Clock<Duration>
    private var pendingSaveTask: Task<Void, Never>?
    private let writeSnapshotData: @Sendable (Data, URL) throws -> Void
    private let removeSnapshotFile: @Sendable (URL) throws -> Void
    /// A test seam: runs on the thread that tokenizes one entry, ahead of the work.
    private let beforeTokenizing: (@Sendable () -> Void)?
    // .default, not .utility: the quit path blocks the main thread on a plain semaphore, which donates no priority.
    private let writeQueue = DispatchQueue(label: "com.parola.search-index-write", qos: .default)
    private let latestGeneration = OSAllocatedUnfairLock(initialState: 0)
    private(set) var snapshotGeneration = 0
    private(set) var entriesEncoded = 0
    private(set) var vocabularySorts = 0
    private(set) var entriesDecoded = 0
    private(set) var flushesAwaitingIndexing = 0

    /// `indexDirectory` holds the snapshot: a `manifest.json`, one file per entry under `entries/` and its body under `bodies/`.
    public init(
        indexDirectory: URL,
        saveDebounce: Duration = .milliseconds(250),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.init(
            indexDirectory: indexDirectory,
            saveDebounce: saveDebounce,
            clock: clock,
            writeSnapshotData: { data, url in try data.write(to: url, options: .atomic) },
            removeSnapshotFile: { url in try FileManager.default.removeItem(at: url) }
        )
    }

    /// An index that answers from memory and never writes the snapshot, for a process that reads a library another one owns.
    init(readingSnapshotIn indexDirectory: URL) {
        self.init(
            indexDirectory: indexDirectory,
            saveDebounce: .milliseconds(250),
            clock: ContinuousClock(),
            writeSnapshotData: { data, url in try data.write(to: url, options: .atomic) },
            persists: false
        )
    }

    init(
        indexDirectory: URL,
        saveDebounce: Duration,
        clock: any Clock<Duration>,
        writeSnapshotData: @escaping @Sendable (Data, URL) throws -> Void,
        removeSnapshotFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        persists: Bool = true,
        beforeTokenizing: (@Sendable () -> Void)? = nil
    ) {
        self.beforeTokenizing = beforeTokenizing
        self.indexDirectory = indexDirectory
        self.saveDebounce = saveDebounce
        self.clock = clock
        self.writeSnapshotData = writeSnapshotData
        self.removeSnapshotFile = removeSnapshotFile
        self.persists = persists
    }

    /// Indexes an entry. `auxiliaryText` (summary, notes, speaker names) is tokenized for search but never shown in snippets.
    /// `boundaries` places each segment inside `text`, so a match can report the time of its first hit.
    /// `fingerprint` records the state of the bundle this text came from, so a later launch can tell
    /// whether the library still holds what was indexed.
    public func index(
        id: String,
        title: String,
        text: String,
        auxiliaryText: String = "",
        boundaries: [SegmentBoundary] = [],
        fingerprint: String = "",
        createdAt: Date
    ) async {
        await ensureLoaded()
        ticketCounter &+= 1
        let ticket = ticketCounter
        indexTickets[id] = ticket
        pendingFingerprints[id] = nil
        let request = RebuildEntry(
            id: id, title: title, text: text, auxiliaryText: auxiliaryText,
            boundaries: boundaries, fingerprint: fingerprint
        )
        let work = Task { await self.finishIndexing(request, ticket: ticket) }
        inFlightIndexes[ticket] = work
        await work.value
    }

    /// Tokenizes off the actor and installs the result unless a later call for the same entry, or a removal, overtook this one.
    private func finishIndexing(_ request: RebuildEntry, ticket: Int) async {
        defer { inFlightIndexes[ticket] = nil }
        let id = request.id
        guard indexTickets[id] == ticket else { return }
        let prepared = await Self.tokenizeOffActor([request], before: beforeTokenizing)
        guard indexTickets[id] == ticket, let prepared = prepared.first else { return }
        indexTickets[id] = nil
        let unchanged = !unsoundBodies.contains(id)
            && entries[id].map { $0.bodyBytes == prepared.entry.bodyBytes && $0.bodyHash == prepared.entry.bodyHash } == true
        install(prepared.entry, words: prepared.words, body: unchanged ? nil : prepared.body, for: id)
        if let fingerprint = pendingFingerprints.removeValue(forKey: id) { applyFingerprint(fingerprint, for: id) }
        scheduleSave()
    }

    /// Swaps one piece of an entry's auxiliary text for another without tokenizing the rest again.
    /// False when the entry is not indexed or is being indexed, so the caller can index it whole instead.
    public func replaceAuxiliaryText(_ old: String, with new: String, for id: String) async -> Bool {
        await ensureLoaded()
        guard indexTickets[id] == nil, let entry = entries[id] else { return false }
        var tallies: [String: Tally] = [:]
        for (position, tokenID) in entry.tokens.enumerated() {
            tallies[vocabulary.words[Int(tokenID)]] = Tally(
                count: position < entry.counts.count ? Int(entry.counts[position]) : 1,
                offset: position < entry.offsets.count ? Int(entry.offsets[position]) : Self.noOffset
            )
        }
        Self.enumerateTokens(in: old) { token, _ in tallies[token]?.count -= 1 }
        Self.enumerateTokens(in: new) { token, _ in tallies[token, default: Tally()].count += 1 }
        // A token the body holds keeps its place however the card changes; one only the old card held goes.
        tallies = tallies.filter { $0.value.count > 0 || $0.value.offset != Self.noOffset }
        let tokens = tallies.keys.sorted()
        let replaced = IndexedEntry(
            title: entry.title,
            tokens: [],
            counts: tokens.map { UInt32(clamping: max(1, tallies[$0]?.count ?? 1)) },
            offsets: tokens.map { Int32(clamping: tallies[$0]?.offset ?? Self.noOffset) },
            boundaryOffsets: entry.boundaryOffsets,
            boundaryCentiseconds: entry.boundaryCentiseconds,
            fingerprint: entry.fingerprint,
            excerpt: entry.excerpt,
            bodyBytes: entry.bodyBytes,
            bodyHash: entry.bodyHash
        )
        install(replaced, words: tokens, body: nil, for: id)
        scheduleSave()
        return true
    }

    public func remove(_ id: String) async {
        await ensureLoaded()
        indexTickets[id] = nil
        pendingFingerprints[id] = nil
        removeFromIndex(id)
        discardBody(of: id)
        if excerptsByEntry.removeValue(forKey: id) != nil { excerptsGeneration &+= 1 }
        scheduleSave()
    }

    /// With `snippets` off every match comes back with an empty snippet, for a caller that fills only
    /// the ones it shows through `withSnippets(_:query:)`: each snippet walks the body to its hit.
    /// Every plain word must appear, as the start of some word of the title, the transcript or what is indexed with them,
    /// whatever its case and accents. When no entry holds them all, the entries holding some come back flagged partial.
    /// A quoted phrase must stand whole in the title or the body; see `LibrarySearchQuery`. `allowed` limits the answer to those entries.
    public func search(_ query: String, snippets: Bool = true, among allowed: Set<String>? = nil) async -> [Match] {
        await search(LibrarySearchQuery(query), snippets: snippets, among: allowed)
    }

    public func search(_ parsed: LibrarySearchQuery, snippets: Bool = true, among allowed: Set<String>? = nil) async -> [Match] {
        let queryWords = Self.queryWords(of: parsed)
        let phrases = Self.phraseTokens(of: parsed)
        guard !queryWords.isEmpty || !phrases.isEmpty else { return [] }
        await ensureLoaded()

        let scope = parsed.scope
        let slotCount = entries.slotCount
        var allowedOrdinals: Set<UInt32>?
        var allowedSlots: [Bool]?
        if let allowed {
            var mask = [Bool](repeating: false, count: slotCount)
            var ordinals = Set<UInt32>()
            for id in allowed {
                if let ordinal = entries.ordinal(of: id) {
                    mask[Int(ordinal)] = true
                    ordinals.insert(ordinal)
                }
            }
            allowedSlots = mask
            allowedOrdinals = ordinals
        }

        let wordIDs = resolvedTokenIDs(for: queryWords)
        let count = queryWords.count
        let fullMask: UInt64 = (UInt64(1) << UInt64(count)) - 1
        var anyMask = [UInt64](repeating: 0, count: slotCount)
        var touched: [UInt32] = []
        for (position, ids) in wordIDs.enumerated() {
            let bit = UInt64(1) << UInt64(position)
            for tokenID in ids {
                for ordinal in vocabulary.postings[Int(tokenID)] {
                    let slot = Int(ordinal)
                    if let allowedSlots, !allowedSlots[slot] { continue }
                    if anyMask[slot] == 0 { touched.append(ordinal) }
                    anyMask[slot] |= bit
                }
            }
        }

        var pass = SearchPass(
            words: queryWords,
            phrases: phrases,
            wordIDs: wordIDs,
            scope: scope,
            fullMask: fullMask,
            allowedOrdinals: allowedOrdinals,
            slotCount: slotCount
        )
        var isPartial = false
        var result: [UInt32]
        var verdicts: [UInt32: PhraseVerdict]
        if count == 0 {
            (result, verdicts) = await refine([], requireAll: true, pass: &pass)
        } else {
            (result, verdicts) = await refine(touched.filter { anyMask[Int($0)] == fullMask }, requireAll: true, pass: &pass)
            if result.isEmpty, count >= 2 {
                (result, verdicts) = await refine(touched, requireAll: false, pass: &pass)
                isPartial = !result.isEmpty
            }
        }
        guard !result.isEmpty else { return [] }

        tally(result, pass: &pass)
        if scope != .transcripts { await scanTitles(result, pass: &pass) }
        let occurrences = pass.occurrences
        let earliest = pass.earliest
        let bodyMask = pass.bodyMask
        let titleScans = pass.titleScans

        var ranked: [(ordinal: UInt32, match: Match)] = []
        ranked.reserveCapacity(result.count)
        for ordinal in result {
            let slot = Int(ordinal)
            guard let entry = entries.entry(at: ordinal) else { continue }
            let verdict = verdicts[ordinal]
            var first = earliest[slot]
            if let offset = verdict?.firstOffset, offset < first { first = offset }
            let scan = titleScans[ordinal]
            let present: UInt64
            switch scope {
            case .titles: present = scan?.mask ?? 0
            case .transcripts: present = bodyMask[slot]
            case nil: present = anyMask[slot]
            }
            let titleMatch = scope != .transcripts && scan.map { $0.mask == fullMask && $0.phrases == phrases.count } ?? false
            ranked.append((ordinal, Match(
                entryID: entries.id(at: ordinal),
                score: present.nonzeroBitCount + phrases.count,
                matchCount: occurrences[slot] + (verdict?.occurrences ?? 0),
                snippet: "",
                highlights: [],
                firstHit: scope == .titles || first == Int.max ? nil : Self.firstHit(atOffset: first, in: entry),
                titleMatch: titleMatch,
                titleHighlights: scan?.highlights ?? [],
                isPartial: isPartial
            )))
        }
        ranked.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
            if lhs.match.titleMatch != rhs.match.titleMatch { return lhs.match.titleMatch }
            if lhs.match.matchCount != rhs.match.matchCount { return lhs.match.matchCount > rhs.match.matchCount }
            return lhs.ordinal < rhs.ordinal
        }
        let results = ranked.map(\.match)
        return snippets ? await withSnippets(results, query: parsed) : results
    }

    /// What one search accumulates as it narrows: counts and body positions per entry slot, and the title scans.
    private struct SearchPass {
        let words: [String]
        let phrases: [[String]]
        let wordIDs: [[UInt32]]
        let scope: LibrarySearchQuery.Scope?
        let fullMask: UInt64
        let allowedOrdinals: Set<UInt32>?
        var occurrences: [Int]
        var earliest: [Int]
        var bodyMask: [UInt64]
        var tallied: [Bool]
        var titleScans: [UInt32: TitleScan] = [:]

        init(
            words: [String], phrases: [[String]], wordIDs: [[UInt32]], scope: LibrarySearchQuery.Scope?,
            fullMask: UInt64, allowedOrdinals: Set<UInt32>?, slotCount: Int
        ) {
            self.words = words
            self.phrases = phrases
            self.wordIDs = wordIDs
            self.scope = scope
            self.fullMask = fullMask
            self.allowedOrdinals = allowedOrdinals
            occurrences = [Int](repeating: 0, count: slotCount)
            earliest = [Int](repeating: Int.max, count: slotCount)
            bodyMask = [UInt64](repeating: 0, count: slotCount)
            tallied = [Bool](repeating: false, count: slotCount)
        }
    }

    /// Counts each word's occurrences in the wanted entries and finds where in their bodies the earliest one stands.
    private func tally(_ wanted: [UInt32], pass: inout SearchPass) {
        var pending = [Bool](repeating: false, count: pass.tallied.count)
        var any = false
        for ordinal in wanted where !pass.tallied[Int(ordinal)] {
            pending[Int(ordinal)] = true
            pass.tallied[Int(ordinal)] = true
            any = true
        }
        guard any else { return }
        let words = vocabulary.words
        for (position, ids) in pass.wordIDs.enumerated() {
            let bit = UInt64(1) << UInt64(position)
            for tokenID in ids {
                for ordinal in vocabulary.postings[Int(tokenID)] where pending[Int(ordinal)] {
                    guard let entry = entries.entry(at: ordinal) else { continue }
                    let slot = Int(ordinal)
                    let at = Self.position(of: tokenID, in: entry, words: words)
                    pass.occurrences[slot] += Self.occurrences(at: at, in: entry)
                    if let offset = Self.bodyOffset(at: at, in: entry) {
                        pass.bodyMask[slot] |= bit
                        if offset < pass.earliest[slot] { pass.earliest[slot] = offset }
                    }
                }
            }
        }
    }

    private func scanTitles(_ ordinals: [UInt32], pass: inout SearchPass) async {
        var items: [(ordinal: UInt32, title: String)] = []
        for ordinal in ordinals where pass.titleScans[ordinal] == nil {
            if let entry = entries.entry(at: ordinal) { items.append((ordinal, entry.title)) }
        }
        guard !items.isEmpty else { return }
        let scanned = await Self.scanTitles(items, words: pass.words, phrases: pass.phrases)
        pass.titleScans.merge(scanned) { first, _ in first }
    }

    /// Keeps the candidates the scope and the quoted phrases allow; `requireAll` asks for every word, not just one.
    private func refine(
        _ candidates: [UInt32], requireAll: Bool, pass: inout SearchPass
    ) async -> (ordinals: [UInt32], verdicts: [UInt32: PhraseVerdict]) {
        var kept = candidates
        let count = pass.words.count
        if count > 0 {
            switch pass.scope {
            case .titles:
                await scanTitles(kept, pass: &pass)
                let scans = pass.titleScans
                kept = kept.filter { ordinal in
                    let mask = scans[ordinal]?.mask ?? 0
                    return requireAll ? mask == pass.fullMask : mask != 0
                }
            case .transcripts:
                tally(kept, pass: &pass)
                let masks = pass.bodyMask
                kept = kept.filter { ordinal in
                    let mask = masks[Int(ordinal)]
                    return requireAll ? mask == pass.fullMask : mask != 0
                }
            case nil:
                break
            }
        }
        guard !pass.phrases.isEmpty else { return (kept, [:]) }
        let limit = count == 0 ? pass.allowedOrdinals : Set(kept)
        let verdicts = await phraseVerdicts(for: pass.phrases, among: limit, scope: pass.scope)
        if count == 0 { return (verdicts.keys.sorted(), verdicts) }
        return (kept.filter { verdicts[$0] != nil }, verdicts)
    }

    /// The matches with their snippets built, as `search` builds them; one whose entry has left the index comes back as it was.
    public func withSnippets(_ matches: [Match], query: String) async -> [Match] {
        await withSnippets(matches, query: LibrarySearchQuery(query))
    }

    public func withSnippets(_ matches: [Match], query parsed: LibrarySearchQuery) async -> [Match] {
        let queryWords = Self.queryWords(of: parsed)
        let phrases = Self.phraseTokens(of: parsed)
        guard !queryWords.isEmpty || !phrases.isEmpty, !matches.isEmpty else { return matches }
        await ensureLoaded()
        let accents = accentIndex()
        var accented: [String: [UInt32]] = [:]
        for word in queryWords { accented[word] = accents.ids(withFoldedPrefix: word) }
        var filled: [Match] = []
        filled.reserveCapacity(matches.count)
        for start in stride(from: 0, to: matches.count, by: Self.snippetBatch) {
            let batch = matches[start..<min(start + Self.snippetBatch, matches.count)]
            filled += await snippets(for: batch, queryWords: queryWords, accented: accented, phrases: phrases)
        }
        return filled
    }

    private func snippets(
        for batch: ArraySlice<Match>, queryWords: [String], accented: [String: [UInt32]], phrases: [[String]]
    ) async -> [Match] {
        var captured: [String: IndexedEntry] = [:]
        for match in batch {
            if let entry = entries[match.entryID] { captured[match.entryID] = entry }
        }
        let bodies = await bodies(for: captured)
        let words = vocabulary.words
        return batch.map { match in
            guard let entry = captured[match.entryID], entries[match.entryID]?.revision == entry.revision,
                  let body = bodies[match.entryID] else { return match }
            let snippet = Self.snippet(for: queryWords, accented: accented, phrases: phrases, body: body, in: entry, words: words)
            return Match(
                entryID: match.entryID,
                score: match.score,
                matchCount: match.matchCount,
                snippet: snippet.text,
                highlights: snippet.highlights,
                firstHit: match.firstHit,
                titleMatch: match.titleMatch,
                titleHighlights: match.titleHighlights,
                isPartial: match.isPartial
            )
        }
    }

    /// Where the query's terms stand in each entry's transcript, one hit per segment that holds any, best first.
    /// `total` counts every such segment; `hits` holds at most `limit` of them (all when nil), in transcript order.
    public func hits(for entryIDs: [String], query: LibrarySearchQuery, limit: Int?) async -> [String: LibrarySearchEntryHits] {
        let queryWords = Self.queryWords(of: query)
        let phrases = Self.phraseTokens(of: query)
        guard !queryWords.isEmpty || !phrases.isEmpty, query.scope != .titles, !entryIDs.isEmpty else { return [:] }
        await ensureLoaded()
        var captured: [String: IndexedEntry] = [:]
        for id in entryIDs {
            if let entry = entries[id] { captured[id] = entry }
        }
        let bodies = await bodies(for: captured)
        var work: [HitWork] = []
        for (id, entry) in captured {
            guard let body = bodies[id] else { continue }
            work.append(HitWork(id: id, body: body, boundaries: entry.boundaryOffsets, centiseconds: entry.boundaryCentiseconds))
        }
        let found = await Self.transcriptHits(work, words: queryWords, phrases: phrases, limit: limit)
        return found.filter { id, _ in entries[id]?.revision == captured[id]?.revision }
    }

    /// The opening of every indexed entry's text, keyed by entry id, or nil when `generation` already names it.
    /// Excerpts are cut as entries are indexed, so a caller that is up to date pays nothing here.
    public func excerpts(after generation: Int) async -> Excerpts? {
        await ensureLoaded()
        guard generation != excerptsGeneration else { return nil }
        return Excerpts(generation: excerptsGeneration, byEntry: excerptsByEntry)
    }

    /// Runs of whitespace collapse to one space and the cut lands on the last word that fits,
    /// so a row never ends mid-word. nil when the entry has nothing to quote.
    public nonisolated static func excerpt(from text: String, maxLength: Int) -> String? {
        guard maxLength > 0 else { return nil }
        var collapsed = ""
        collapsed.reserveCapacity(maxLength + 1)
        var pendingSpace = false
        // Counted as it grows: `String.count` walks the whole string, and this loop would ask it per character.
        var length = 0
        for character in text {
            if character.isWhitespace {
                pendingSpace = length > 0
                continue
            }
            if pendingSpace {
                collapsed.append(" ")
                length += 1
                pendingSpace = false
            }
            collapsed.append(character)
            length += 1
            if length > maxLength { break }
        }
        guard length > 0 else { return nil }
        guard length > maxLength else { return collapsed }
        return StreamingText.head(of: collapsed, maxChars: maxLength) + "…"
    }

    /// Writes any pending debounced snapshot to disk. Call before app termination.
    public func flush() async {
        let task = pendingSaveTask
        pendingSaveTask = nil
        task?.cancel()
        while let indexing = inFlightIndexes.values.first {
            flushesAwaitingIndexing += 1
            await indexing.value
            flushesAwaitingIndexing -= 1
        }
        guard persists, isLoaded else { return }
        await saveSnapshot()
        await drainWrites()
    }

    /// How far the index is from the bundles `fingerprints` describes.
    struct Staleness: Sendable, Equatable {
        /// The snapshot was absent or unusable, so every entry has to be read again.
        var needsRebuild = false
        /// Bundles that are new or have moved since they were indexed.
        var changed: Set<String> = []
        /// Entries whose bundle has left the library.
        var removed: Set<String> = []

        var isCurrent: Bool { !needsRebuild && changed.isEmpty && removed.isEmpty }
    }

    /// Bundles added, removed or rewritten behind this index show up here, so only they are read again.
    func staleness(matching fingerprints: [String: String]) async -> Staleness {
        await ensureLoaded()
        guard rebuildNeed == .none else { return Staleness(needsRebuild: true) }
        return Staleness(
            changed: Set(fingerprints.lazy.filter { self.entries[$0.key]?.fingerprint != $0.value }.map(\.key)),
            removed: Set(entries.keys.lazy.filter { fingerprints[$0] == nil })
        )
    }

    /// True when the snapshot is unusable, or when it was built from a different set of bundles
    /// than `fingerprints` describes — bundles added, removed or rewritten behind the app included.
    func needsRebuild(matching fingerprints: [String: String]) async -> Bool {
        await !staleness(matching: fingerprints).isCurrent
    }

    /// Records that an entry's bundle moved without its text changing, so the next launch does not
    /// read the newer file as a reason to rebuild.
    func refreshFingerprint(_ fingerprint: String, for id: String) async {
        await ensureLoaded()
        if indexTickets[id] != nil {
            pendingFingerprints[id] = fingerprint
            return
        }
        applyFingerprint(fingerprint, for: id)
    }

    private func applyFingerprint(_ fingerprint: String, for id: String) {
        guard let existing = entries[id], existing.fingerprint != fingerprint, !unsoundBodies.contains(id) else { return }
        entries[id] = IndexedEntry(
            title: existing.title,
            tokens: existing.tokens,
            counts: existing.counts,
            offsets: existing.offsets,
            boundaryOffsets: existing.boundaryOffsets,
            boundaryCentiseconds: existing.boundaryCentiseconds,
            fingerprint: fingerprint,
            excerpt: existing.excerpt,
            bodyBytes: existing.bodyBytes,
            bodyHash: existing.bodyHash,
            revision: existing.revision
        )
        dirtyEntryIDs.insert(id)
        isDirty = true
        scheduleSave()
    }

    /// Callers must hold off `index` and `remove` across this call: it suspends while it tokenizes, and the install that follows replaces every entry.
    func rebuild(entries rebuilt: [RebuildEntry]) async {
        await ensureLoaded()
        // Tokenized before the old index is dropped, so a search during the pass still answers from it.
        let prepared = await Self.tokenizeOffActor(rebuilt)
        entries.removeAll()
        vocabulary.removeAll()
        dirtyEntryIDs.removeAll()
        dirtyBodyIDs.removeAll()
        pendingBodies.removeAll()
        indexTickets.removeAll()
        pendingFingerprints.removeAll()
        sortedTokenIDs = nil
        for entry in prepared {
            install(entry.entry, words: entry.words, body: entry.body, for: entry.id)
        }
        let kept = Set(prepared.map(\.id))
        let dropped = excerptsByEntry.keys.filter { !kept.contains($0) }
        if !dropped.isEmpty {
            for id in dropped { excerptsByEntry.removeValue(forKey: id) }
            excerptsGeneration &+= 1
        }
        rebuildNeed = .none
        // A library with nothing to index still needs its empty snapshot on disk, or every launch rescans.
        isDirty = true
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        await saveSnapshot()
    }

    /// Replaces the entries a scan found changed and drops the gone ones; callers hold off `index` and `remove`, as for `rebuild`.
    func reconcile(entries changed: [RebuildEntry], removing removed: Set<String>) async {
        await ensureLoaded()
        let prepared = await Self.tokenizeOffActor(changed)
        for id in removed {
            removeFromIndex(id)
            discardBody(of: id)
            if excerptsByEntry.removeValue(forKey: id) != nil { excerptsGeneration &+= 1 }
        }
        for entry in prepared {
            install(entry.entry, words: entry.words, body: entry.body, for: entry.id)
        }
        scheduleSave()
    }

    /// Decodes only the owner's entry files written since this index last read the snapshot; false means load it whole.
    func refreshFromSnapshot() async -> Bool {
        guard isLoaded else { return loadTask == nil }
        let directory = indexDirectory
        let stamp = Self.modificationDate(of: Self.manifestURL(in: directory))
        let since = snapshotStamp
        let known = Set(entries.keys)
        let read = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.snapshotChanges(in: directory, since: since, known: known))
            }
        }
        guard let changes = read else { return false }
        for id in snapshotListed.subtracting(changes.listed) {
            removeFromIndex(id)
            discardBody(of: id)
            if excerptsByEntry.removeValue(forKey: id) != nil { excerptsGeneration &+= 1 }
        }
        for entry in changes.decoded {
            discardBody(of: entry.id)
            install(entry.entry, words: entry.words, body: nil, for: entry.id)
        }
        entriesDecoded &+= changes.decoded.count
        snapshotStamp = stamp
        snapshotListed = changes.listed
        return true
    }

    /// An entry whose body is missing or is not the one it was indexed with is left out, and the owner marks it stale.
    private func bodies(for captured: [String: IndexedEntry]) async -> [String: String] {
        var found: [String: String] = [:]
        var onDisk: [String: IndexedEntry] = [:]
        for (id, entry) in captured {
            if let pending = pendingBodies[id] { found[id] = pending.text } else { onDisk[id] = entry }
        }
        guard !onDisk.isEmpty else { return found }
        let directory = Self.bodiesDirectory(in: indexDirectory)
        let wanted = onDisk
        let read = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.readBodies(wanted, in: directory))
            }
        }
        if persists {
            for id in read.unsound where !unsoundBodies.contains(id) && entries[id]?.revision == captured[id]?.revision {
                markUnsound(id)
            }
        }
        return found.merging(read.found) { memory, _ in memory }
    }

    private func markUnsound(_ id: String) {
        guard let existing = entries[id] else { return }
        unsoundBodies.insert(id)
        entries[id] = IndexedEntry(
            title: existing.title,
            tokens: existing.tokens,
            counts: existing.counts,
            offsets: existing.offsets,
            boundaryOffsets: existing.boundaryOffsets,
            boundaryCentiseconds: existing.boundaryCentiseconds,
            fingerprint: "",
            excerpt: existing.excerpt,
            bodyBytes: existing.bodyBytes,
            bodyHash: existing.bodyHash,
            revision: existing.revision
        )
        dirtyEntryIDs.insert(id)
        isDirty = true
        scheduleSave()
    }

    private static func readBodies(
        _ expected: [String: IndexedEntry], in directory: URL
    ) -> (found: [String: String], unsound: [String]) {
        let ids = Array(expected.keys)
        var texts = [String?](repeating: nil, count: ids.count)
        texts.withUnsafeMutableBufferPointer { buffer in
            // Each iteration owns its slot, so the shared buffer never races.
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: ids.count) { position in
                guard let entry = expected[ids[position]] else { return }
                let data = (try? Data(contentsOf: bodyURL(ids[position], in: directory))) ?? Data()
                guard digest(of: data) == (entry.bodyBytes, entry.bodyHash) else { return }
                slots[position] = String(decoding: data, as: UTF8.self)
            }
        }
        var found: [String: String] = [:]
        var unsound: [String] = []
        for (id, text) in zip(ids, texts) {
            if let text { found[id] = text } else { unsound.append(id) }
        }
        return (found, unsound)
    }

    /// FNV-1a over the UTF-8 bytes: cheap enough to run on every body read, enough to tell a body from a different one.
    private static func digest(of data: Data) -> (Int, UInt64) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return (data.count, hash)
    }

    private static func digest(of text: String) -> (Int, UInt64) {
        var hash: UInt64 = 0xcbf29ce484222325
        var count = 0
        for byte in text.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
            count += 1
        }
        return (count, hash)
    }

    private func discardBody(of id: String) {
        pendingBodies.removeValue(forKey: id)
        dirtyBodyIDs.remove(id)
        unsoundBodies.remove(id)
    }

    private func ensureLoaded() async {
        guard !isLoaded else { return }
        let task: Task<LoadResult, Never>
        if let loadTask {
            task = loadTask
        } else {
            let directory = indexDirectory
            snapshotStamp = Self.modificationDate(of: Self.manifestURL(in: directory))
            task = Task.detached(priority: .utility) {
                await Self.loadSnapshotOffPool(at: directory)
            }
            loadTask = task
        }
        let result = await task.value
        guard !isLoaded else { return }
        isLoaded = true
        // The task would otherwise hold the loaded state for the index's lifetime, beside the copy edits make.
        loadTask = nil
        legacySnapshotPresent = result.legacySnapshotPresent
        switch result.outcome {
        case .loaded(let state):
            entries = state.entries
            vocabulary = state.vocabulary
            snapshotListed = Set(state.entries.keys)
            entriesDecoded &+= state.entries.count
            sortedTokenIDs = nil
            excerptsByEntry = state.entries.excerpts
            if !excerptsByEntry.isEmpty { excerptsGeneration &+= 1 }
        case .staleDiscarded:
            ParolaLog.notice(.libraryIndex, "search index snapshot discarded, rebuilding")
            rebuildNeed = .staleSnapshot
        case .missing:
            rebuildNeed = .absentSnapshot
        }
    }

    private static func manifestURL(in directory: URL) -> URL {
        directory.appendingPathComponent("manifest.json")
    }

    private static func entriesDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("entries", isDirectory: true)
    }

    private static func entryURL(_ id: String, in entriesDirectory: URL) -> URL {
        entriesDirectory.appendingPathComponent("\(id).json")
    }

    private static func bodiesDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("bodies", isDirectory: true)
    }

    private static func bodyURL(_ id: String, in bodiesDirectory: URL) -> URL {
        bodiesDirectory.appendingPathComponent("\(id).txt")
    }

    /// The single file v10 and earlier wrote, beside the directory that replaced it.
    private static func legacySnapshotURL(for directory: URL) -> URL {
        directory.appendingPathExtension("json")
    }

    /// The reads and the parallel decode would otherwise hold a cooperative-pool thread for the whole load.
    private static func loadSnapshotOffPool(at directory: URL) async -> LoadResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: loadSnapshot(at: directory))
            }
        }
    }

    private static func loadSnapshot(at directory: URL) -> LoadResult {
        let legacy = FileManager.default.fileExists(atPath: legacySnapshotURL(for: directory).path)
        guard let data = try? Data(contentsOf: manifestURL(in: directory)) else {
            return LoadResult(outcome: legacy ? .staleDiscarded : .missing, legacySnapshotPresent: legacy)
        }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == snapshotVersion else {
            return LoadResult(outcome: .staleDiscarded, legacySnapshotPresent: legacy)
        }
        let ids = manifest.entries.keys.sorted()
        guard let decoded = decodeEntries(ids, in: entriesDirectory(in: directory)) else {
            return LoadResult(outcome: .staleDiscarded, legacySnapshotPresent: legacy)
        }
        var entries = EntryTable()
        entries.reserveCapacity(decoded.count)
        var vocabulary = Vocabulary()
        var holders: [Int] = []
        var tokenIDs: [[UInt32]] = []
        tokenIDs.reserveCapacity(decoded.count)
        for (id, entry) in zip(ids, decoded) {
            // A file left behind by a write that failed under a manifest a later save wrote: stale, not current.
            guard entry.id == id, manifest.entries[id] == entry.fingerprint else {
                return LoadResult(outcome: .staleDiscarded, legacySnapshotPresent: legacy)
            }
            let interned = entry.tokens.map { vocabulary.intern($0).id }
            if holders.count < vocabulary.words.count {
                holders.append(contentsOf: repeatElement(0, count: vocabulary.words.count - holders.count))
            }
            for tokenID in interned { holders[Int(tokenID)] += 1 }
            tokenIDs.append(interned)
        }
        for (tokenID, count) in holders.enumerated() { vocabulary.reservePostings(count, for: UInt32(tokenID)) }
        for (position, entry) in zip(ids, decoded).enumerated() {
            let ordinal = entries.insert(indexedEntry(from: entry.1, tokens: tokenIDs[position]), for: entry.0)
            for tokenID in tokenIDs[position] { vocabulary.appendAscending(ordinal, to: tokenID) }
        }
        return LoadResult(
            outcome: .loaded(LoadedState(entries: entries, vocabulary: vocabulary)),
            legacySnapshotPresent: legacy
        )
    }

    private static func indexedEntry(from entry: SnapshotEntry, tokens: [UInt32] = []) -> IndexedEntry {
        IndexedEntry(
            title: entry.title,
            tokens: tokens,
            counts: entry.counts,
            offsets: entry.offsets,
            boundaryOffsets: entry.boundaryOffsets,
            boundaryCentiseconds: entry.boundaryCentiseconds,
            fingerprint: entry.fingerprint,
            excerpt: entry.excerpt,
            bodyBytes: entry.bodyBytes,
            bodyHash: entry.bodyHash
        )
    }

    private struct SnapshotChanges: Sendable {
        let listed: Set<String>
        let decoded: [PreparedEntry]
    }

    /// The owner's current manifest, with the entries it lists that are new to `known` or were written after `since`.
    private static func snapshotChanges(in directory: URL, since: Date?, known: Set<String>) -> SnapshotChanges? {
        guard let data = try? Data(contentsOf: manifestURL(in: directory)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == snapshotVersion else { return nil }
        let entriesDirectory = entriesDirectory(in: directory)
        let ids = manifest.entries.keys.filter { id in
            guard let since, known.contains(id) else { return true }
            // A tie decodes again: an entry written in the same instant as the manifest last read may be newer than it.
            return modificationDate(of: entryURL(id, in: entriesDirectory)).map { $0 >= since } ?? true
        }.sorted()
        guard let decoded = decodeEntries(ids, in: entriesDirectory) else { return nil }
        var prepared: [PreparedEntry] = []
        for (id, entry) in zip(ids, decoded) {
            guard entry.id == id, manifest.entries[id] == entry.fingerprint else { return nil }
            prepared.append(PreparedEntry(id: id, entry: indexedEntry(from: entry), words: entry.tokens, body: ""))
        }
        return SnapshotChanges(listed: Set(manifest.entries.keys), decoded: prepared)
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// nil when a row the manifest lists is missing or will not decode or whose tokens are not strictly ascending: the snapshot is then stale as a whole.
    private static func decodeEntries(_ ids: [String], in entriesDirectory: URL) -> [SnapshotEntry]? {
        guard !ids.isEmpty else { return [] }
        var decoded = [SnapshotEntry?](repeating: nil, count: ids.count)
        decoded.withUnsafeMutableBufferPointer { buffer in
            // Each iteration owns its slot, so the shared buffer never races.
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: ids.count) { position in
                guard let data = try? Data(contentsOf: entryURL(ids[position], in: entriesDirectory)) else { return }
                guard let entry = SnapshotEntry.decode(data), isAscending(entry.tokens) else { return }
                slots[position] = entry
            }
        }
        var entries: [SnapshotEntry] = []
        entries.reserveCapacity(ids.count)
        for entry in decoded {
            guard let entry else { return nil }
            entries.append(entry)
        }
        return entries
    }

    private static func isAscending(_ tokens: [String]) -> Bool {
        var previous: String?
        for token in tokens {
            if let previous, previous >= token { return false }
            previous = token
        }
        return true
    }

    private static func tokenizeOffActor(_ rebuilt: [RebuildEntry], before: (@Sendable () -> Void)? = nil) async -> [PreparedEntry] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                before?()
                continuation.resume(returning: tokenizeInParallel(rebuilt))
            }
        }
    }

    /// One `NLTokenizer` per entry, never shared: the tokenizer is not thread-safe.
    private static func tokenizeInParallel(_ rebuilt: [RebuildEntry]) -> [PreparedEntry] {
        guard !rebuilt.isEmpty else { return [] }
        var prepared = [PreparedEntry?](repeating: nil, count: rebuilt.count)
        prepared.withUnsafeMutableBufferPointer { buffer in
            // Each iteration owns its slot, so the shared buffer never races.
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: rebuilt.count) { position in
                let source = rebuilt[position]
                let tokenized = makeIndexedEntry(
                    title: source.title,
                    text: source.text,
                    auxiliaryText: source.auxiliaryText,
                    boundaries: source.boundaries,
                    fingerprint: source.fingerprint
                )
                slots[position] = PreparedEntry(id: source.id, entry: tokenized.entry, words: tokenized.words, body: source.text)
            }
        }
        return prepared.compactMap { $0 }
    }

    private static func makeIndexedEntry(
        title: String,
        text: String,
        auxiliaryText: String,
        boundaries: [SegmentBoundary],
        fingerprint: String
    ) -> (entry: IndexedEntry, words: [String]) {
        var tallies: [String: Tally] = [:]
        enumerateTokens(in: title) { token, _ in tallies[token, default: Tally()].count += 1 }
        enumerateTokens(in: text) { token, offset in tallies[token, default: Tally()].add(at: offset) }
        enumerateTokens(in: auxiliaryText) { token, _ in tallies[token, default: Tally()].count += 1 }
        let tokens = tallies.keys.sorted()
        let bodyDigest = digest(of: text)
        let entry = IndexedEntry(
            title: title,
            tokens: [],
            counts: tokens.map { UInt32(clamping: tallies[$0]?.count ?? 0) },
            offsets: tokens.map { Int32(clamping: tallies[$0]?.offset ?? noOffset) },
            boundaryOffsets: boundaries.map { Int32(clamping: $0.textOffset) },
            boundaryCentiseconds: boundaries.map { centiseconds($0.seconds) },
            fingerprint: fingerprint,
            excerpt: excerpt(from: text, maxLength: excerptLength),
            bodyBytes: bodyDigest.0,
            bodyHash: bodyDigest.1
        )
        return (entry, tokens)
    }

    /// A nil `body` leaves the one already held or on disk as it is.
    private func install(_ entry: IndexedEntry, words: [String], body: String?, for id: String) {
        removeFromIndex(id)
        var entry = entry
        var vocabularyGrew = false
        entry.tokens = words.map { word in
            let interned = vocabulary.intern(word)
            if interned.isNew { vocabularyGrew = true }
            return interned.id
        }
        revisionCounter &+= 1
        entry.revision = revisionCounter
        let ordinal = entries.insert(entry, for: id)
        if let body {
            unsoundBodies.remove(id)
            bodySequence &+= 1
            pendingBodies[id] = PendingBody(text: body, sequence: bodySequence)
            dirtyBodyIDs.insert(id)
        }
        if excerptsByEntry[id] != entry.excerpt {
            excerptsByEntry[id] = entry.excerpt
            excerptsGeneration &+= 1
        }
        dirtyEntryIDs.insert(id)
        for tokenID in entry.tokens { vocabulary.insert(ordinal, into: tokenID) }
        if vocabularyGrew { sortedTokenIDs = nil }
        isDirty = true
    }

    private func removeFromIndex(_ id: String) {
        guard let (entry, ordinal) = entries.removeValue(forKey: id) else { return }
        dirtyEntryIDs.remove(id)
        var vocabularyShrank = false
        for tokenID in entry.tokens {
            if vocabulary.remove(ordinal, from: tokenID) { vocabularyShrank = true }
        }
        if vocabularyShrank { sortedTokenIDs = nil }
        isDirty = true
    }

    private static func snapshotEntry(id: String, entry: IndexedEntry, words: [String]) -> SnapshotEntry {
        SnapshotEntry(
            id: id,
            title: entry.title,
            excerpt: entry.excerpt,
            bodyBytes: entry.bodyBytes,
            bodyHash: entry.bodyHash,
            tokens: entry.tokens.map { words[Int($0)] },
            counts: entry.counts,
            offsets: entry.offsets,
            boundaryOffsets: entry.boundaryOffsets,
            boundaryCentiseconds: entry.boundaryCentiseconds,
            fingerprint: entry.fingerprint
        )
    }

    private static func firstIndex(in sorted: [UInt32], atLeast key: String, words: [String]) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if words[Int(sorted[mid])] < key { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func position(of tokenID: UInt32, in entry: IndexedEntry, words: [String]) -> Int? {
        let position = firstIndex(in: entry.tokens, atLeast: words[Int(tokenID)], words: words)
        guard position < entry.tokens.count, entry.tokens[position] == tokenID else { return nil }
        return position
    }

    /// An entry whose counts went missing still proves the token is in it, so the floor is 1.
    private static func occurrences(at position: Int?, in entry: IndexedEntry) -> Int {
        guard let position, position < entry.counts.count else { return 1 }
        return max(1, Int(entry.counts[position]))
    }

    /// nil for a token that only occurs in the title or the auxiliary text, which have no position.
    private static func bodyOffset(at position: Int?, in entry: IndexedEntry) -> Int? {
        guard let position, position < entry.offsets.count else { return nil }
        let offset = entry.offsets[position]
        return offset >= 0 ? Int(offset) : nil
    }

    private static func firstHit(atOffset offset: Int, in entry: IndexedEntry) -> Match.FirstHit? {
        guard !entry.boundaryOffsets.isEmpty,
              entry.boundaryCentiseconds.count == entry.boundaryOffsets.count else { return nil }
        // The offsets rise strictly, so the hit belongs to the last boundary at or before it.
        var low = 0
        var high = entry.boundaryOffsets.count
        while low < high {
            let mid = (low + high) / 2
            if Int(entry.boundaryOffsets[mid]) <= offset { low = mid + 1 } else { high = mid }
        }
        let index = max(0, low - 1)
        return Match.FirstHit(
            seconds: Double(entry.boundaryCentiseconds[index]) / 100,
            segmentIndex: index,
            textOffset: offset
        )
    }

    /// A phrase's words as the index reads them, lowercased and without accents; one that has no word left is dropped.
    private static func phraseTokens(of query: LibrarySearchQuery) -> [[String]] {
        query.phrases.map { tokenize($0).map(folded) }.filter { !$0.isEmpty }
    }

    private static func folded(_ token: String) -> String {
        token.utf8.allSatisfy { $0 < 0x80 } ? token : token.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Where `phrase`'s words stand next to each other in `text`, in characters and without overlap.
    private static func phraseRanges(_ phrase: [String], in text: String, firstOnly: Bool = false) -> [Range<Int>] {
        guard !phrase.isEmpty else { return [] }
        var found: [Range<Int>] = []
        var recent: [(token: String, offset: Int, start: String.Index)] = []
        walkTokens(in: text) { token, offset, range in
            recent.append((folded(token), offset, range.lowerBound))
            if recent.count > phrase.count { recent.removeFirst() }
            guard recent.count == phrase.count, zip(recent, phrase).allSatisfy({ $0.0.token == $0.1 }) else { return true }
            found.append(recent[0].offset..<(recent[0].offset + text.distance(from: recent[0].start, to: range.upperBound)))
            recent.removeAll()
            return !firstOnly
        }
        return found
    }

    private struct PhraseVerdict: Sendable {
        let occurrences: Int
        let firstOffset: Int?
    }

    /// The entries that hold every phrase whole in their title or body, and where; `among` limits the entries looked at.
    /// The postings narrow the field to entries holding each phrase's words, and only those have their text read.
    /// A `scope` of titles or transcripts looks in that one place only.
    private func phraseVerdicts(
        for phrases: [[String]], among limit: Set<UInt32>?, scope: LibrarySearchQuery.Scope?
    ) async -> [UInt32: PhraseVerdict] {
        let variants = accentIndex().byFolded
        var pool = limit
        for phrase in phrases {
            var holding: Set<UInt32>?
            for word in Set(phrase) {
                var holders = Set<UInt32>()
                var ids = variants[word] ?? []
                if let exact = vocabulary.id(of: word) { ids.append(exact) }
                for id in ids { holders.formUnion(vocabulary.postings[Int(id)]) }
                holding = holding.map { $0.intersection(holders) } ?? holders
            }
            pool = pool.map { $0.intersection(holding ?? []) } ?? holding
            if pool?.isEmpty != false { return [:] }
        }
        var captured: [UInt32: (id: String, entry: IndexedEntry)] = [:]
        for ordinal in pool ?? [] {
            if let entry = entries.entry(at: ordinal) { captured[ordinal] = (entries.id(at: ordinal), entry) }
        }
        let bodies = await bodies(for: Dictionary(captured.values.map { ($0.id, $0.entry) }, uniquingKeysWith: { first, _ in first }))
        let work = captured.map { (ordinal: $0.key, title: $0.value.entry.title, body: bodies[$0.value.id]) }
        let verdicts = await Self.verify(phrases, in: work, inTitle: scope != .transcripts, inBody: scope != .titles)
        return verdicts.filter { ordinal, _ in
            guard let held = captured[ordinal] else { return false }
            return entries.id(at: ordinal) == held.id && entries.entry(at: ordinal)?.revision == held.entry.revision
        }
    }

    private static func verify(
        _ phrases: [[String]], in work: [(ordinal: UInt32, title: String, body: String?)], inTitle: Bool, inBody: Bool
    ) async -> [UInt32: PhraseVerdict] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var verdicts = [PhraseVerdict?](repeating: nil, count: work.count)
                verdicts.withUnsafeMutableBufferPointer { buffer in
                    // Each iteration owns its slot, so the shared buffer never races.
                    nonisolated(unsafe) let slots = buffer
                    DispatchQueue.concurrentPerform(iterations: work.count) { position in
                        var occurrences = 0
                        var first: Int?
                        for phrase in phrases {
                            let bodyRanges = inBody ? work[position].body.map { phraseRanges(phrase, in: $0) } ?? [] : []
                            let titleCount = inTitle ? phraseRanges(phrase, in: work[position].title).count : 0
                            let found = titleCount + bodyRanges.count
                            guard found > 0 else { return }
                            occurrences += found
                            if let start = bodyRanges.first?.lowerBound, start < first ?? Int.max { first = start }
                        }
                        slots[position] = PhraseVerdict(occurrences: occurrences, firstOffset: first)
                    }
                }
                var out: [UInt32: PhraseVerdict] = [:]
                for (item, verdict) in zip(work, verdicts) { if let verdict { out[item.ordinal] = verdict } }
                continuation.resume(returning: out)
            }
        }
    }

    private func accentIndex() -> AccentIndex {
        if let accentedTokens { return accentedTokens }
        let built = AccentIndex(vocabulary: vocabulary)
        accentedTokens = built
        return built
    }

    /// Builds the sorted token list the prefix lookups binary-search, once per change of vocabulary.
    private func ensureVocabularyOrder() {
        guard sortedTokenIDs == nil else { return }
        let words = vocabulary.words
        sortedTokenIDs = vocabulary.liveIDs.sorted { words[Int($0)] < words[Int($1)] }
        vocabularySorts &+= 1
    }

    /// For each word, every index token it starts: the ones spelled with it as a prefix, then accented ones that only match once their accents are dropped.
    private func resolvedTokenIDs(for queryWords: [String]) -> [[UInt32]] {
        guard !queryWords.isEmpty else { return [] }
        ensureVocabularyOrder()
        let tokens = sortedTokenIDs ?? []
        let vocabularyWords = vocabulary.words
        let accents = accentIndex()
        return queryWords.map { word in
            let lower = Self.firstIndex(in: tokens, atLeast: word, words: vocabularyWords)
            let upper = Self.firstIndex(in: tokens, atLeast: word + "\u{10FFFF}", words: vocabularyWords)
            var ids = tokens[lower..<upper].filter { vocabularyWords[Int($0)].hasPrefix(word) }
            ids += accents.ids(withFoldedPrefix: word).filter { !vocabularyWords[Int($0)].hasPrefix(word) }
            return ids
        }
    }

    private static let maxQueryWords = 32

    /// Whether the query holds any word or phrase the index can look up; a lone letter or a bare token holds none.
    static func hasTerms(in query: LibrarySearchQuery) -> Bool {
        !queryWords(of: query).isEmpty || !phraseTokens(of: query).isEmpty
    }

    /// The query's plain words as the index reads them: lowercased, accents dropped, each once.
    static func queryWords(of query: LibrarySearchQuery) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        for token in tokenize(query.plain) {
            let word = folded(token)
            if seen.insert(word).inserted { words.append(word) }
            if words.count == maxQueryWords { break }
        }
        return words
    }

    /// The words of `text` as the index splits them, in lowercase; a lone character is none.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        enumerateTokens(in: text) { token, _ in tokens.append(token) }
        return tokens
    }

    /// Visits each token with the character offset it starts at. The offsets walk forward with the
    /// tokenizer, so the whole pass stays linear in the text's length.
    private static func enumerateTokens(in text: String, _ visit: (String, Int) -> Void) {
        walkTokens(in: text) { token, offset, _ in
            visit(token, offset)
            return true
        }
    }

    /// `visit` returns false to stop the walk.
    private static func walkTokens(in text: String, _ visit: (String, Int, Range<String.Index>) -> Bool) {
        guard !text.isEmpty else { return }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var cursor = text.startIndex
        var offset = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = text[range].lowercased()
            guard token.count > 1 else { return true }
            offset += text.distance(from: cursor, to: range.lowerBound)
            cursor = range.lowerBound
            return visit(token, offset, range)
        }
    }

    private struct TitleScan: Sendable {
        var mask: UInt64 = 0
        var phrases = 0
        var highlights: [Highlight] = []
    }

    /// Which of the words start a word of the title, which phrases stand in it, and where, in characters.
    private static func scanTitle(_ title: String, words: [String], phrases: [[String]]) -> TitleScan {
        var scan = TitleScan()
        var marks: [Highlight] = []
        if !words.isEmpty {
            walkTokens(in: title) { token, offset, _ in
                let key = folded(token)
                var longest = 0
                for (position, word) in words.enumerated() where key.hasPrefix(word) {
                    scan.mask |= UInt64(1) << UInt64(position)
                    longest = max(longest, word.count)
                }
                if longest > 0 { marks.append(Highlight(start: offset, length: longest)) }
                return true
            }
        }
        for phrase in phrases {
            let found = phraseRanges(phrase, in: title)
            guard !found.isEmpty else { continue }
            scan.phrases += 1
            marks += found.map { Highlight(start: $0.lowerBound, length: $0.count) }
        }
        scan.highlights = mergeOverlapping(marks.sorted { $0.start < $1.start })
        return scan
    }

    private static func scanTitles(
        _ items: [(ordinal: UInt32, title: String)], words: [String], phrases: [[String]]
    ) async -> [UInt32: TitleScan] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var scans = [TitleScan?](repeating: nil, count: items.count)
                scans.withUnsafeMutableBufferPointer { buffer in
                    // Each iteration owns its slot, so the shared buffer never races.
                    nonisolated(unsafe) let slots = buffer
                    DispatchQueue.concurrentPerform(iterations: items.count) { position in
                        slots[position] = scanTitle(items[position].title, words: words, phrases: phrases)
                    }
                }
                var out: [UInt32: TitleScan] = [:]
                for (item, scan) in zip(items, scans) { if let scan { out[item.ordinal] = scan } }
                continuation.resume(returning: out)
            }
        }
    }

    private struct HitWork: Sendable {
        let id: String
        let body: String
        let boundaries: [Int32]
        let centiseconds: [UInt32]
    }

    private struct Occurrence {
        let start: Int
        let length: Int
        let wordLength: Int
        let bits: UInt64
    }

    private static let snippetLeadingContext = 60
    private static let snippetTrailingContext = 90

    private static func transcriptHits(
        _ work: [HitWork], words: [String], phrases: [[String]], limit: Int?
    ) async -> [String: LibrarySearchEntryHits] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var found = [LibrarySearchEntryHits?](repeating: nil, count: work.count)
                found.withUnsafeMutableBufferPointer { buffer in
                    // Each iteration owns its slot, so the shared buffer never races.
                    nonisolated(unsafe) let slots = buffer
                    DispatchQueue.concurrentPerform(iterations: work.count) { position in
                        slots[position] = entryHits(work[position], words: words, phrases: phrases, limit: limit)
                    }
                }
                var out: [String: LibrarySearchEntryHits] = [:]
                for (item, hits) in zip(work, found) { if let hits { out[item.id] = hits } }
                continuation.resume(returning: out)
            }
        }
    }

    private static func segmentIndex(containing offset: Int, in boundaries: [Int32]) -> Int {
        var low = 0
        var high = boundaries.count
        while low < high {
            let mid = (low + high) / 2
            if Int(boundaries[mid]) <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    /// One hit per segment that holds a term. The segments holding the most distinct terms come first, then the earliest; the cut is returned in transcript order.
    private static func entryHits(_ item: HitWork, words: [String], phrases: [[String]], limit: Int?) -> LibrarySearchEntryHits {
        let body = item.body
        var occurrences: [Occurrence] = []
        if !words.isEmpty {
            walkTokens(in: body) { token, offset, range in
                let key = folded(token)
                var bits: UInt64 = 0
                var longest = 0
                for (position, word) in words.enumerated() where key.hasPrefix(word) {
                    bits |= UInt64(1) << UInt64(position)
                    longest = max(longest, word.count)
                }
                if bits != 0 {
                    let whole = body.distance(from: range.lowerBound, to: range.upperBound)
                    occurrences.append(Occurrence(start: offset, length: longest, wordLength: whole, bits: bits))
                }
                return true
            }
        }
        for (position, phrase) in phrases.enumerated() {
            let bit = UInt64(1) << UInt64(min(words.count + position, 63))
            for range in phraseRanges(phrase, in: body) {
                occurrences.append(Occurrence(start: range.lowerBound, length: range.count, wordLength: range.count, bits: bit))
            }
        }
        guard !occurrences.isEmpty else { return LibrarySearchEntryHits(total: 0, hits: []) }
        occurrences.sort { $0.start < $1.start }

        struct Group {
            let segment: Int
            var range: Range<Int>
            var bits: UInt64
        }
        var groups: [Group] = []
        for (index, occurrence) in occurrences.enumerated() {
            let segment = segmentIndex(containing: occurrence.start, in: item.boundaries)
            if let last = groups.last, last.segment == segment {
                groups[groups.count - 1].range = last.range.lowerBound..<(index + 1)
                groups[groups.count - 1].bits |= occurrence.bits
            } else {
                groups.append(Group(segment: segment, range: index..<(index + 1), bits: occurrence.bits))
            }
        }
        var chosen = groups
        if let limit, limit < groups.count {
            let best = groups.sorted { lhs, rhs in
                if lhs.bits.nonzeroBitCount != rhs.bits.nonzeroBitCount { return lhs.bits.nonzeroBitCount > rhs.bits.nonzeroBitCount }
                return lhs.segment < rhs.segment
            }
            chosen = Array(best.prefix(max(0, limit))).sorted { $0.segment < $1.segment }
        }

        var cursor = body.startIndex
        var cursorOffset = 0
        func index(at offset: Int) -> String.Index {
            if offset < cursorOffset {
                cursor = body.startIndex
                cursorOffset = 0
            }
            cursor = body.index(cursor, offsetBy: offset - cursorOffset, limitedBy: body.endIndex) ?? body.endIndex
            cursorOffset = offset
            return cursor
        }

        var hits: [LibrarySearchHit] = []
        hits.reserveCapacity(chosen.count)
        for group in chosen {
            let first = occurrences[group.range.lowerBound]
            let segmentStart = item.boundaries.isEmpty ? 0 : Int(item.boundaries[group.segment])
            let isLast = group.segment + 1 >= item.boundaries.count
            let nextStart = isLast ? Int.max : Int(item.boundaries[group.segment + 1])
            let hitEnd = first.start + first.length
            let windowStart = max(segmentStart, first.start - snippetLeadingContext)
            let windowEnd = max(hitEnd, min(nextStart, hitEnd + snippetTrailingContext))
            let lower = index(at: windowStart)
            let hitLower = index(at: first.start)
            let hitUpper = index(at: hitEnd)
            var upper = index(at: windowEnd)
            // The body tells whether a space parts two segments: Chinese and Japanese have none, unless the entry was indexed when they did.
            if windowEnd == nextStart, upper > hitUpper, body[body.index(before: upper)].isWhitespace { upper = body.index(before: upper) }
            let endsSegment = windowEnd == nextStart || (windowEnd == nextStart - 1 && upper < body.endIndex && body[upper].isWhitespace)
            let words = alignedToWords(lower..<upper, in: body, keeping: hitLower..<hitUpper)
            let aligned = (windowStart == segmentStart ? lower : words.lowerBound)..<(endsSegment ? upper : words.upperBound)
            let alignedStart = windowStart + body.distance(from: lower, to: aligned.lowerBound)
            let text = String(body[aligned])
            let length = text.count
            let cutBefore = alignedStart > segmentStart
            let cutAfter = isLast ? aligned.upperBound < body.endIndex : !endsSegment && hitEnd < nextStart
            let shift = cutBefore ? 1 : 0
            var marks: [Highlight] = []
            for occurrence in occurrences[group.range] {
                let start = occurrence.start - alignedStart
                let end = start + occurrence.length
                guard end > 0, start < length else { continue }
                let clipped = max(0, start)
                marks.append(Highlight(start: clipped + shift, length: min(end, length) - clipped))
            }
            let wordEnd = body.index(hitLower, offsetBy: first.wordLength, limitedBy: body.endIndex) ?? body.endIndex
            let seconds = group.segment < item.centiseconds.count ? Double(item.centiseconds[group.segment]) / 100 : 0
            hits.append(LibrarySearchHit(
                segmentIndex: group.segment,
                seconds: seconds,
                textOffset: first.start,
                word: String(body[hitLower..<wordEnd]),
                snippet: (cutBefore ? "…" : "") + text + (cutAfter ? "…" : ""),
                highlights: mergeOverlapping(marks)
            ))
        }
        return LibrarySearchEntryHits(total: groups.count, hits: hits)
    }

    /// Engine timings are Float32 widened to Double, which JSON writes as `12.399999618530273`;
    /// hundredths keep the snapshot small and still land on the right second.
    private static func centiseconds(_ seconds: Double) -> UInt32 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt32(exactly: (seconds * 100).rounded()) ?? 0
    }

    private static func snippet(
        for queryTokens: [String], accented: [String: [UInt32]], phrases: [[String]], body: String, in entry: IndexedEntry, words: [String]
    ) -> (text: String, highlights: [Highlight]) {
        var hit = earliestHit(of: queryTokens, accented: accented, in: entry, words: words)
        for phrase in phrases {
            guard let range = phraseRanges(phrase, in: body, firstOnly: true).first,
                  range.lowerBound <= hit?.offset ?? Int.max else { continue }
            hit = Hit(offset: range.lowerBound, length: range.count)
        }
        return makeSnippet(text: body, tokens: queryTokens, phrases: phrases, hit: hit)
    }

    /// Where the body first holds a word some query token starts; at a tie the longer token wins, never set order.
    private static func earliestHit(
        of queryTokens: [String], accented: [String: [UInt32]], in entry: IndexedEntry, words: [String]
    ) -> Hit? {
        var best: Hit?
        for queryToken in queryTokens {
            for id in accented[queryToken] ?? [] {
                guard let offset = bodyOffset(at: position(of: id, in: entry, words: words), in: entry) else { continue }
                if offset < best?.offset ?? Int.max
                    || (offset == best?.offset && queryToken.count > best?.length ?? 0) {
                    best = Hit(offset: offset, length: queryToken.count)
                }
            }
            // The same range `search` reads: sorted by scalars, then held to the prefix by characters.
            let lower = firstIndex(in: entry.tokens, atLeast: queryToken, words: words)
            let upper = firstIndex(in: entry.tokens, atLeast: queryToken + "\u{10FFFF}", words: words)
            for position in lower..<upper where words[Int(entry.tokens[position])].hasPrefix(queryToken) {
                guard let offset = bodyOffset(at: position, in: entry) else { continue }
                if offset < best?.offset ?? Int.max
                    || (offset == best?.offset && queryToken.count > best?.length ?? 0) {
                    best = Hit(offset: offset, length: queryToken.count)
                }
            }
        }
        return best
    }

    /// `hit` comes from the index, so the body is walked to the window and never searched.
    private static func makeSnippet(
        text: String,
        tokens: [String],
        phrases: [[String]],
        hit: Hit?
    ) -> (text: String, highlights: [Highlight]) {
        guard !text.isEmpty else { return ("", []) }
        var firstHit: Range<String.Index>?
        if let hit,
           let lower = text.index(text.startIndex, offsetBy: hit.offset, limitedBy: text.endIndex),
           lower < text.endIndex {
            let upper = text.index(lower, offsetBy: hit.length, limitedBy: text.endIndex) ?? text.endIndex
            firstHit = lower..<upper
        }
        let window: Range<String.Index>
        if let firstHit {
            let lowerIdx = text.index(firstHit.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
            let upperIdx = text.index(firstHit.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
            window = lowerIdx..<upperIdx
        } else {
            window = text.startIndex..<(text.index(text.startIndex, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex)
        }
        let snippetRange = Self.alignedToWords(window, in: text, keeping: firstHit)
        let body = String(text[snippetRange])
        var highlights: [Highlight] = []
        for token in tokens {
            var cursor = body.startIndex
            while let hit = body.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: cursor..<body.endIndex) {
                let start = body.distance(from: body.startIndex, to: hit.lowerBound)
                let length = body.distance(from: hit.lowerBound, to: hit.upperBound)
                highlights.append(Highlight(start: start, length: length))
                cursor = hit.upperBound
            }
        }
        for phrase in phrases {
            highlights += phraseRanges(phrase, in: body).map { Highlight(start: $0.lowerBound, length: $0.count) }
        }
        highlights.sort { $0.start < $1.start }
        // An ellipsis says the line was cut out of a longer one; the leading one shifts every offset.
        let leading = snippetRange.lowerBound == text.startIndex ? "" : "…"
        let trailing = snippetRange.upperBound < text.endIndex ? "…" : ""
        let shift = leading.count
        let shifted = shift == 0 ? highlights : highlights.map { Highlight(start: $0.start + shift, length: $0.length) }
        return (leading + body + trailing, mergeOverlapping(shifted))
    }

    /// Pulls both cuts onto the nearest whole word, never past the hit itself: a snippet that starts or
    /// ends mid-word reads as a typo rather than as an excerpt.
    private static func alignedToWords(
        _ window: Range<String.Index>,
        in text: String,
        keeping hit: Range<String.Index>?
    ) -> Range<String.Index> {
        var lower = window.lowerBound
        var upper = window.upperBound
        let stopAdvancing = hit?.lowerBound ?? window.upperBound
        let stopRetreating = hit?.upperBound ?? window.lowerBound
        if lower > text.startIndex, !text[text.index(before: lower)].isWhitespace {
            lower = ScriptSpacing.firstCut(in: text, from: lower, before: stopAdvancing) ?? stopAdvancing
            while lower < stopAdvancing, text[lower].isWhitespace { lower = text.index(after: lower) }
        }
        if upper < text.endIndex, !text[upper].isWhitespace {
            upper = ScriptSpacing.lastCut(in: text, from: upper, after: stopRetreating) ?? stopRetreating
            while upper > stopRetreating, text[text.index(before: upper)].isWhitespace { upper = text.index(before: upper) }
        }
        return lower < upper ? lower..<upper : window
    }

    private static func mergeOverlapping(_ highlights: [Highlight]) -> [Highlight] {
        guard !highlights.isEmpty else { return [] }
        var merged: [Highlight] = []
        for h in highlights {
            if let last = merged.last, h.start <= last.start + last.length {
                let end = max(last.start + last.length, h.start + h.length)
                merged.removeLast()
                merged.append(Highlight(start: last.start, length: end - last.start))
            } else {
                merged.append(h)
            }
        }
        return merged
    }

    private func scheduleSave() {
        guard persists, isDirty, pendingSaveTask == nil else { return }
        let debounce = retryDelay
        let clock = clock
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: debounce, clock: clock)
            if Task.isCancelled { return }
            await self?.persistAfterDebounce()
        }
    }

    /// The debounce, doubled for each write in a row that failed, so a folder that cannot be written is not retried at the debounce's rate.
    private var retryDelay: Duration {
        guard failedWriteStreak > 0 else { return saveDebounce }
        return max(saveDebounce, min(Self.longestRetryDelay, saveDebounce * (1 << min(failedWriteStreak - 1, 20))))
    }

    private func persistAfterDebounce() async {
        pendingSaveTask = nil
        await saveSnapshot()
    }

    // Saving before the rebuild lands would leave a current-version snapshot a later launch trusts: partial after a stale discard, empty where the file was absent.
    private var canPersistSnapshot: Bool {
        switch rebuildNeed {
        case .none: true
        case .staleSnapshot: false
        case .absentSnapshot: !entries.isEmpty
        }
    }

    private func saveSnapshot() async {
        guard persists, canPersistSnapshot, isDirty else { return }
        isDirty = false
        let pending = dirtyEntryIDs
        let pendingBodyIDs = dirtyBodyIDs
        dirtyEntryIDs.removeAll()
        dirtyBodyIDs.removeAll()
        snapshotGeneration &+= 1
        let generation = snapshotGeneration
        latestGeneration.withLock { $0 = generation }
        let write = SnapshotWrite(
            entries: pending.compactMap { id in entries[id].map { Self.snapshotEntry(id: id, entry: $0, words: vocabulary.words) } },
            bodies: pendingBodyIDs.compactMap { id in
                pendingBodies[id].map { BodyWrite(id: id, text: $0.text, sequence: $0.sequence) }
            },
            manifest: Manifest(version: Self.snapshotVersion, entries: entries.fingerprints),
            generation: generation,
            removesLegacySnapshot: legacySnapshotPresent
        )
        let result = await writeSnapshot(write)
        entriesEncoded &+= result.encoded
        switch result.outcome {
        case .written:
            snapshotWriteFailing = false
            failedWriteStreak = 0
            legacySnapshotPresent = false
            releaseBodies(write.bodies)
        case .superseded:
            // The entry files landed; the newer generation writes the manifest that lists them.
            releaseBodies(write.bodies)
        case .failed(let error):
            // The retries back off until a write lands, so only the first of a run is logged.
            failedWriteStreak += 1
            if !snapshotWriteFailing {
                snapshotWriteFailing = true
                ParolaLog.error(
                    .libraryIndex, "search index snapshot write failed",
                    [.count: .int(entries.count), .error: .error(error)]
                )
            }
            dirtyEntryIDs.formUnion(pending)
            dirtyBodyIDs.formUnion(pendingBodyIDs.filter { pendingBodies[$0] != nil })
            isDirty = true
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
            scheduleSave()
        }
    }

    private func releaseBodies(_ written: [BodyWrite]) {
        guard persists else { return }
        for body in written where pendingBodies[body.id]?.sequence == body.sequence {
            pendingBodies.removeValue(forKey: body.id)
        }
    }

    private func writeSnapshot(_ write: SnapshotWrite) async -> WriteResult {
        let directory = indexDirectory
        let writeData = writeSnapshotData
        let removeFile = removeSnapshotFile
        let latestGeneration = latestGeneration
        return await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume(returning: Self.performWrite(
                    write, in: directory, writeData: writeData,
                    removeFile: removeFile, latestGeneration: latestGeneration
                ))
            }
        }
    }

    /// Bodies land first, then entry files, then the manifest, so a write interrupted anywhere reads as stale, never as complete; a body that outlives its entry file fails the entry's digest and is not quoted.
    private static func performWrite(
        _ write: SnapshotWrite,
        in directory: URL,
        writeData: @Sendable (Data, URL) throws -> Void,
        removeFile: @Sendable (URL) throws -> Void,
        latestGeneration: OSAllocatedUnfairLock<Int>
    ) -> WriteResult {
        let entriesDirectory = entriesDirectory(in: directory)
        var encoded = 0
        do {
            let bodiesDirectory = bodiesDirectory(in: directory)
            try FileManager.default.createDirectory(at: entriesDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: bodiesDirectory, withIntermediateDirectories: true)
            for body in write.bodies {
                try writeData(Data(body.text.utf8), bodyURL(body.id, in: bodiesDirectory))
            }
            let encoder = JSONEncoder()
            for entry in write.entries {
                let data = try encoder.encode(entry)
                encoded += 1
                try writeData(data, entryURL(entry.id, in: entriesDirectory))
            }
            let listed = Set(write.manifest.entries.keys)
            for url in unlistedEntryFiles(in: entriesDirectory, keeping: listed)
                + unlistedBodyFiles(in: bodiesDirectory, keeping: listed) {
                try? removeFile(url)
            }
            // A snapshot that lost the race must not list an older set than the newer one it queued behind.
            guard latestGeneration.withLock({ $0 }) == write.generation else {
                return WriteResult(encoded: encoded, outcome: .superseded)
            }
            try writeData(try encoder.encode(write.manifest), manifestURL(in: directory))
            if write.removesLegacySnapshot { try? removeFile(legacySnapshotURL(for: directory)) }
            return WriteResult(encoded: encoded, outcome: .written)
        } catch {
            return WriteResult(encoded: encoded, outcome: .failed(error))
        }
    }

    /// Also catches an atomic write's crash-orphaned temp file, which carries no `.json` extension.
    private static func unlistedEntryFiles(in entriesDirectory: URL, keeping ids: Set<String>) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: entriesDirectory, includingPropertiesForKeys: [.isRegularFileKey]
        )) ?? []
        return contents.filter { url in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
            return !ids.contains(url.deletingPathExtension().lastPathComponent)
        }
    }

    private static func unlistedBodyFiles(in bodiesDirectory: URL, keeping ids: Set<String>) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: bodiesDirectory, includingPropertiesForKeys: [.isRegularFileKey]
        )) ?? []
        return contents.filter { url in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
            return url.pathExtension != "txt" || !ids.contains(url.deletingPathExtension().lastPathComponent)
        }
    }

    private func drainWrites() async {
        let queue = writeQueue
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}
