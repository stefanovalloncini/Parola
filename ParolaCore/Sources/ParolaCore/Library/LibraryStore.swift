import Foundation
import MachO
import os

public actor LibraryStore {
    public enum LibraryError: Error, LocalizedError {
        case notFound(String)
        case inTrash(String)
        case notInTrash(String)
        /// A write made from content the entry no longer holds, because a trim or a restore swapped it meanwhile.
        case staleContent(String)

        public var errorDescription: String? {
            switch self {
            case .notFound(let id): return "Library entry \(id) not found."
            case .inTrash: return "This transcript is in Recently Deleted. Restore it to open it."
            case .notInTrash: return "This transcript isn't in Recently Deleted."
            case .staleContent: return "This transcript changed while the edit was waiting to be saved."
            }
        }
    }

    /// A few slots, most recently used last: back-and-forth navigation stays free without pinning several multi-megabyte transcripts in memory.
    struct LoadedEntryCache {
        private var slots: [(id: LibraryEntry.ID, value: LoadedEntry)] = []
        private let capacity: Int

        init(capacity: Int) {
            self.capacity = capacity
        }

        mutating func value(for id: LibraryEntry.ID) -> LoadedEntry? {
            guard let index = slots.firstIndex(where: { $0.id == id }) else { return nil }
            let slot = slots.remove(at: index)
            slots.append(slot)
            return slot.value
        }

        mutating func insert(_ value: LoadedEntry, for id: LibraryEntry.ID) {
            slots.removeAll { $0.id == id }
            slots.append((id, value))
            if slots.count > capacity { slots.removeFirst(slots.count - capacity) }
        }

        /// A manifest edit refreshes the entry in place; it is not a use, so it leaves recency alone.
        mutating func patch(_ entry: LibraryEntry) {
            guard let index = slots.firstIndex(where: { $0.id == entry.id }) else { return }
            var document = slots[index].value.document
            document.manifest = entry.manifest
            if let measured = entry.manifest.durationSeconds, measured > 0 {
                document.transcript.durationSeconds = measured
            }
            slots[index].value = LoadedEntry(entry: entry, document: document)
        }

        mutating func remove(_ id: LibraryEntry.ID) {
            slots.removeAll { $0.id == id }
        }

        mutating func removeAll() {
            slots.removeAll()
        }
    }

    /// Who keeps the library's search index up to date on disk.
    public enum Role: Sendable {
        /// The app: it builds, saves and backfills the index and the bundles' manifests.
        case owner
        /// The CLI, the MCP server, an intent outside the app: reads the library beside its owner.
        /// Its index lives in memory, caught up from the bundles, and nothing it reads is written back.
        case reader
    }

    /// Set before the first `shared` access to point it at another folder, as `--library` does.
    public nonisolated(unsafe) static var sharedLibraryOverride: URL?

    /// A reader: every process that reaches for it reads a library the app owns.
    public static let shared: LibraryStore = {
        precondition(
            !isTestProcess,
            "LibraryStore.shared is the user's real library; a test must inject a scratch one."
        )
        return LibraryStore(
            libraryURL: sharedLibraryOverride ?? defaultLibraryURL,
            extraIndexer: SpotlightIndexer(),
            role: .reader
        )
    }()

    /// Whether a test bundle is loaded into this process. Neither `XCTestConfigurationFilePath` nor
    /// `Bundle.main` identifies a `swift test` run — its main bundle is swiftpm-testing-helper and it
    /// loads no XCTest — so the check is on the loaded images, which both runners agree on.
    public static var isTestProcess: Bool {
        if NSClassFromString("XCTestCase") != nil { return true }
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { continue }
            if String(cString: name).contains(".xctest") { return true }
        }
        return false
    }

    public static var defaultLibraryURL: URL {
        AppVariant.current.applicationSupport.appending(path: "Library", directoryHint: .isDirectory)
    }

    public nonisolated let libraryURL: URL
    public nonisolated let role: Role
    private var searchIndex: LibrarySearchIndex
    private let extraIndexer: LibraryIndexer?
    private var cachedActive: [LibraryEntry]?
    private var cachedDeleted: [LibraryEntry]?
    var cachedLoaded = LoadedEntryCache(capacity: 3)
    private var listCacheEpoch = 0
    private nonisolated let listingFailureLogged = OSAllocatedUnfairLock(initialState: false)
    /// Moves with a write to one bundle, so a decode of another entry isn't thrown away; `storeGeneration` moves with a write that names no entry.
    private var bundleGenerations: [LibraryEntry.ID: Int] = [:]
    /// A key is a bundle whose turn is held; its value is the calls waiting for it, in order.
    private var mutationTurns: [LibraryEntry.ID: [CheckedContinuation<Void, Never>]] = [:]
    private var storeGeneration = 0
    /// The library folder's modification date as of the last scan or this store's own last add or removal; a reader's change signal.
    private var folderStamp: Date?
    /// The bundle names of the last scan, kept current with this store's own adds and removals; nil until a scan.
    var bundleNames: Set<String>?
    /// The folder's date when `bundleNames` last matched the disk, so a check that finds it unmoved needs no listing.
    private var bundleNamesStamp: Date?
    /// A reader's view of the owner's index snapshot as of its last `reloadIfChangedElsewhere`.
    private var seenSnapshotStamp: Date?
    private var indexReadyTask: Task<Void, Never>?
    private var searchIndexNeedsCheck = false
    private var digestBackfillTask: Task<Void, Never>?
    private var linkBackfillTask: Task<Void, Never>?
    private var extraIndexerPassStarted = false
    private nonisolated let extraIndexerJobs: AsyncStream<@Sendable () async -> Void>.Continuation?
    private nonisolated let didDecodeDocument: (@Sendable () -> Void)?
    private nonisolated let didWriteBundle: (@Sendable () -> Void)?
    private nonisolated let didRemoveMedia: (@Sendable (URL) -> Void)?
    private nonisolated let willCatchUpSearchIndex: (@Sendable () async -> Void)?
    nonisolated let trimStep: (@Sendable (TrimStep) throws -> Void)?
    nonisolated let trimRendered: (@Sendable () async -> Void)?
    nonisolated let copiesBundles: Bool
    nonisolated let didFlush: (@Sendable (URL) -> Void)?

    /// `mirrorsToSpotlight` is how a sandbox or a test keeps its entries out of the user's Spotlight results.
    public init(libraryURL: URL = LibraryStore.defaultLibraryURL, mirrorsToSpotlight: Bool = true) {
        self.init(libraryURL: libraryURL, extraIndexer: mirrorsToSpotlight ? SpotlightIndexer() : nil)
    }

    /// Delegates through `storeAt:`, a label this init cannot itself spell, so dropping `seams:` here is a compile error, not a self-delegating recursion.
    public init(libraryURL: URL, extraIndexer: LibraryIndexer?, role: Role = .owner) {
        self.init(storeAt: libraryURL, extraIndexer: extraIndexer, seams: TestSeams(), role: role)
    }

    /// One struct, not two params, so this init's signature can never collide with the public ones by argument count; the hooks run off the actor after a decode and after `add` writes a bundle.
    struct TestSeams: Sendable {
        var didDecodeDocument: (@Sendable () -> Void)?
        var didWriteBundle: (@Sendable () -> Void)?
        var willCatchUpSearchIndex: (@Sendable () async -> Void)?
        var didRemoveMedia: (@Sendable (URL) -> Void)?
        /// Runs after each step of a trim or a restore; a throw there stops it as an error would, or as a crash does for ``TrimCrash``.
        var trimStep: (@Sendable (TrimStep) throws -> Void)?
        /// Runs once a trim's audio is rendered, before it takes the entry's turn.
        var trimRendered: (@Sendable () async -> Void)?
        /// Stages bundles by copying, as on a volume that can't clone.
        var copiesBundles = false
        /// Runs before each file a trim or a restore flushes to disk.
        var didFlush: (@Sendable (URL) -> Void)?

        init(
            didDecodeDocument: (@Sendable () -> Void)? = nil,
            didWriteBundle: (@Sendable () -> Void)? = nil,
            willCatchUpSearchIndex: (@Sendable () async -> Void)? = nil,
            didRemoveMedia: (@Sendable (URL) -> Void)? = nil,
            trimStep: (@Sendable (TrimStep) throws -> Void)? = nil,
            trimRendered: (@Sendable () async -> Void)? = nil,
            copiesBundles: Bool = false,
            didFlush: (@Sendable (URL) -> Void)? = nil
        ) {
            self.didDecodeDocument = didDecodeDocument
            self.didWriteBundle = didWriteBundle
            self.willCatchUpSearchIndex = willCatchUpSearchIndex
            self.didRemoveMedia = didRemoveMedia
            self.trimStep = trimStep
            self.trimRendered = trimRendered
            self.copiesBundles = copiesBundles
            self.didFlush = didFlush
        }
    }

    init(
        storeAt libraryURL: URL,
        extraIndexer: LibraryIndexer?,
        seams: TestSeams,
        role: Role = .owner
    ) {
        self.libraryURL = libraryURL
        self.role = role
        self.extraIndexer = extraIndexer
        self.didDecodeDocument = seams.didDecodeDocument
        self.didWriteBundle = seams.didWriteBundle
        self.willCatchUpSearchIndex = seams.willCatchUpSearchIndex
        self.didRemoveMedia = seams.didRemoveMedia
        self.trimStep = seams.trimStep
        self.trimRendered = seams.trimRendered
        self.copiesBundles = seams.copiesBundles
        self.didFlush = seams.didFlush
        // Extra-indexer calls drain FIFO on one background worker: CoreSpotlight's XPC can
        // stall indefinitely (observed on ad-hoc dev builds), and a best-effort mirror index
        // must never block the library write path.
        if extraIndexer != nil {
            var continuation: AsyncStream<@Sendable () async -> Void>.Continuation?
            let jobs = AsyncStream<@Sendable () async -> Void> { continuation = $0 }
            self.extraIndexerJobs = continuation
            Task.detached(priority: .utility) {
                for await job in jobs { await job() }
            }
        } else {
            self.extraIndexerJobs = nil
        }
        let indexDirectory = Self.indexDirectory(in: libraryURL)
        switch role {
        case .owner:
            // Made here, not by the first index save, which would move the folder's date after a scan took it.
            try? FileManager.default.createDirectory(at: indexDirectory, withIntermediateDirectories: true)
            self.searchIndex = LibrarySearchIndex(indexDirectory: indexDirectory)
        case .reader:
            self.searchIndex = LibrarySearchIndex(readingSnapshotIn: indexDirectory)
        }
    }

    deinit {
        extraIndexerJobs?.finish()
    }

    public func list() async -> [LibraryEntry] {
        if let cachedActive { return cachedActive }
        await primeCaches()
        return cachedActive ?? []
    }

    public func listDeleted() async -> [LibraryEntry] {
        if let cachedDeleted { return cachedDeleted }
        await primeCaches()
        return cachedDeleted ?? []
    }

    /// `list()` for a caller that must tell an empty library from a folder that wouldn't list, which is nil.
    public func listIfRead() async -> [LibraryEntry]? {
        if cachedActive == nil { await primeCaches() }
        return cachedActive
    }

    /// `listDeleted()` with the same difference.
    func listDeletedIfRead() async -> [LibraryEntry]? {
        if cachedDeleted == nil { await primeCaches() }
        return cachedDeleted
    }

    /// Best first: the most of the query's words, a title that holds all of them, the most occurrences, the newest entry, then the id,
    /// so a query answers in the same order every time. Only the first `snippetLimit` matches carry a snippet;
    /// `withSnippets(_:query:)` fills the rest when they are shown. `context` resolves `person:` and `folder:` tokens.
    public func search(
        _ query: String, snippetLimit: Int = .max, context: LibrarySearchContext = .empty
    ) async -> [LibrarySearchIndex.Match] {
        let parsed = LibrarySearchQuery(query)
        let ranked = await rankedMatches(for: parsed, context: context).matches
        guard snippetLimit > 0 else { return ranked }
        let head = await readySearchIndex().withSnippets(Array(ranked.prefix(snippetLimit)), query: parsed)
        return head + ranked.dropFirst(snippetLimit)
    }

    /// One ranked, grouped answer for the palette and the results page. The first `detailLimit` entries carry up to `hitLimit`
    /// transcript hits each; `hits(for:query:limit:)` fills in the rest as a list shows them. `now` resolves relative dates in the query.
    public func results(
        for query: String,
        context: LibrarySearchContext = .empty,
        hitLimit: Int = 3,
        detailLimit: Int = 50,
        facetLimit: Int = 8,
        now: Date = Date()
    ) async -> LibrarySearchResults {
        let parsed = LibrarySearchQuery(query, now: now)
        let (ranked, active) = await rankedMatches(for: parsed, context: context)
        let detailIDs = ranked.prefix(max(0, detailLimit)).map(\.entryID)
        let hasTerms = LibrarySearchIndex.hasTerms(in: parsed)
        let hitsByID = hasTerms && !detailIDs.isEmpty
            ? await readySearchIndex().hits(for: detailIDs, query: parsed, limit: max(0, hitLimit))
            : [:]
        let detailed = Set(detailIDs)
        let entries = ranked.map { match -> LibrarySearchResults.Entry in
            let hasDetail = hasTerms && detailed.contains(match.entryID)
            let found = hitsByID[match.entryID]
            let inTranscript = match.firstHit != nil || (found?.total ?? 0) > 0
            let estimate = inTranscript ? max(1, match.matchCount - match.titleHighlights.count) : 0
            return LibrarySearchResults.Entry(
                entryID: match.entryID,
                isPartial: match.isPartial,
                matchedTerms: match.score,
                titleMatch: match.titleMatch,
                titleHighlights: match.titleHighlights,
                inTranscript: inTranscript,
                hitCount: hasDetail ? found?.total ?? 0 : estimate,
                hits: found?.hits ?? [],
                hasDetail: hasDetail,
                firstHit: match.firstHit
            )
        }
        let free = parsed.freeText
        let counts = LibrarySearchResults.Counts(
            recordings: entries.count,
            titleMatches: entries.filter(\.titleMatch).count,
            transcriptRecordings: entries.filter(\.inTranscript).count,
            transcriptHits: entries.reduce(0) { $0 + $1.hitCount },
            hitsAreExact: !hasTerms || detailed.count >= entries.count
        )
        let limit = max(0, facetLimit)
        return LibrarySearchResults(
            query: parsed,
            entries: entries,
            isPartial: entries.first?.isPartial ?? false,
            counts: counts,
            people: free.isEmpty ? [] : Array(LibrarySearchSuggestions.people(matching: free, entries: active, context: context).prefix(limit)),
            folders: free.isEmpty ? [] : Array(LibrarySearchSuggestions.folders(matching: free, entries: active, context: context).prefix(limit)),
            labels: free.isEmpty ? [] : Array(LibrarySearchSuggestions.labels(matching: free, entries: active).prefix(limit))
        )
    }

    /// The transcript hits of the entries a list is about to show, for a query `results` left them out of.
    public func hits(for entryIDs: [String], query: String, limit: Int? = 3) async -> [String: LibrarySearchEntryHits] {
        await readySearchIndex().hits(for: entryIDs, query: LibrarySearchQuery(query), limit: limit)
    }

    /// The values a token can take, filtered by what is typed after its colon: `completions(forToken: "person", prefix: "an")`.
    /// Takes `person`, `folder`, `label`, `lang` and `in`; any other token has nothing to complete.
    public func completions(
        forToken token: String, prefix: String, context: LibrarySearchContext = .empty, limit: Int = 8
    ) async -> [LibrarySearchSuggestion] {
        guard let kind = LibrarySearchQuery.Token.Kind(rawValue: token.lowercased()) else { return [] }
        if cachedActive == nil { await primeCaches() }
        let active = cachedActive ?? []
        let found: [LibrarySearchSuggestion]
        switch kind {
        case .person: found = LibrarySearchSuggestions.people(matching: prefix, entries: active, context: context)
        case .folder: found = LibrarySearchSuggestions.folders(matching: prefix, entries: active, context: context)
        case .label: found = LibrarySearchSuggestions.labels(matching: prefix, entries: active)
        case .lang: found = LibrarySearchSuggestions.languages(matching: prefix, entries: active)
        case .scope: found = LibrarySearchSuggestions.scopes(matching: prefix)
        case .after, .before: found = []
        }
        return Array(found.prefix(max(0, limit)))
    }

    private func rankedMatches(
        for parsed: LibrarySearchQuery, context: LibrarySearchContext
    ) async -> (matches: [LibrarySearchIndex.Match], active: [LibraryEntry]) {
        let index = await readySearchIndex()
        if cachedActive == nil { await primeCaches() }
        let active = cachedActive ?? []
        let byID = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var allowed: Set<String>?
        if parsed.hasEntryFilters || context.folder != nil {
            let filter = LibrarySearchFilter(query: parsed, context: context, entries: active)
            allowed = Set(active.filter(filter.allows).map(\.id))
        }
        let found: [LibrarySearchIndex.Match]
        if LibrarySearchIndex.hasTerms(in: parsed) {
            found = await index.search(parsed, snippets: false, among: allowed)
        } else {
            found = (allowed ?? []).map { LibrarySearchIndex.Match(entryID: $0, score: 0, snippet: "") }
        }
        let ranked = found
            .compactMap { match in byID[match.entryID].map { (match: match, createdAt: $0.createdAt) } }
            .sorted { lhs, rhs in
                if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
                if lhs.match.titleMatch != rhs.match.titleMatch { return lhs.match.titleMatch }
                if lhs.match.matchCount != rhs.match.matchCount { return lhs.match.matchCount > rhs.match.matchCount }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.match.entryID < rhs.match.entryID
            }
            .map(\.match)
        return (ranked, active)
    }

    /// Builds the snippets `search` left empty, for the matches a list is about to show.
    public func withSnippets(_ matches: [LibrarySearchIndex.Match], query: String) async -> [LibrarySearchIndex.Match] {
        await readySearchIndex().withSnippets(matches, query: query)
    }

    /// The opening text of every indexed entry, so a list can show what an entry says, or nil when
    /// `generation` is the one the caller already holds. The index answers from memory; nothing here reads a bundle.
    public func excerpts(after generation: Int) async -> LibrarySearchIndex.Excerpts? {
        await readySearchIndex().excerpts(after: generation)
    }

    /// Writes any pending debounced search-index snapshot to disk. Call before the app terminates.
    public func flush() async {
        await searchIndex.flush()
    }

    /// Bytes held by every bundle in the library, deleted ones included. nil when the directory
    /// cannot be listed.
    public func sizeOnDisk() async -> UInt64? {
        let url = libraryURL
        return await offActorIO(qos: .utility) { Self.bundleBytes(in: url) }
    }

    private static func bundleBytes(in libraryURL: URL) -> UInt64? {
        let manager = FileManager.default
        guard let contents = try? contents(of: libraryURL) else { return nil }
        var total: UInt64 = 0
        for bundle in contents where bundle.pathExtension == "parola" {
            guard let files = manager.enumerator(
                at: bundle,
                includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]
            ) else { continue }
            for case let file as URL in files {
                let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
                total += UInt64(max(0, values?.totalFileAllocatedSize ?? values?.fileSize ?? 0))
            }
        }
        return total
    }

    /// Loads the search index and brings it up to date with the bundles, so the first search or
    /// excerpt read doesn't wait on it. Nothing loads the index before something asks for it.
    public func warmSearchIndex() async {
        await ensureSearchIndexReady()
    }

    /// A reader can swap its index mid catch-up, so callers read only the one this hands back once it is ready.
    private func readySearchIndex() async -> LibrarySearchIndex {
        var index = searchIndex
        for _ in 0..<8 {
            await ensureSearchIndexReady()
            guard index !== searchIndex else { return index }
            index = searchIndex
        }
        // Only exists to terminate: whatever is current gets one more catch-up before anyone reads it.
        await ensureSearchIndexReady()
        return searchIndex
    }

    private func ensureSearchIndexReady() async {
        if indexReadyTask == nil || searchIndexNeedsCheck {
            searchIndexNeedsCheck = false
            // Chained, so two checks never reconcile the same index at once.
            let previous = indexReadyTask
            indexReadyTask = Task {
                await previous?.value
                if await !catchUpSearchIndex() { searchIndexNeedsCheck = true }
            }
        }
        await indexReadyTask?.value
    }

    /// A reader that never searched holds no index to keep current: its first search catches up from the bundles.
    private var keepsSearchIndexCurrent: Bool {
        role == .owner || indexReadyTask != nil
    }

    var hasRequestedSearchIndex: Bool { indexReadyTask != nil }

    /// Reads only the bundles the index lacks or holds older copies of; false when the folder would not list.
    private func catchUpSearchIndex() async -> Bool {
        let index = searchIndex
        await willCatchUpSearchIndex?()
        let url = libraryURL
        let epoch = listCacheEpoch
        let stamp = Self.folderStamp(of: url)
        let scan = await offActorIO(qos: .utility) { [self] in indexScan(at: url) }
        guard let scan else { return false }
        // The list caches want the same scan; skip it if a mutation landed while it ran.
        if cachedActive == nil, epoch == listCacheEpoch { applyScan(scan.folder, folderStamp: stamp) }
        if role == .owner {
            startSourceDigestBackfill(scan.entries)
            startSourceLinkBackfill(scan.entries)
        }
        let staleness = await index.staleness(matching: scan.fingerprints)
        guard !staleness.isCurrent else { return true }
        let indexable = scan.entries.filter {
            $0.deletedAt == nil && (staleness.needsRebuild || staleness.changed.contains($0.id))
        }
        let rebuilt = await offActorIO(qos: .utility) { [stampsLinks = role == .owner] in
            var unreadable = 0
            var links: [(entry: LibraryEntry, link: String)] = []
            let entries = indexable.map { entry -> LibrarySearchIndex.RebuildEntry in
                let fingerprint = scan.fingerprints[entry.id] ?? ""
                // Dropping it would leave the index short of the fingerprints and rebuild for ever.
                guard let doc = try? ParolaDocument.read(at: entry.bundleURL) else {
                    unreadable += 1
                    return .init(
                        id: entry.id, title: entry.title, text: "",
                        auxiliaryText: Self.searchAuxiliaryText(
                            notes: entry.segmentNotes, takeNotes: entry.takeNotes, transcript: nil,
                            aiTitle: entry.aiTitle, shortSummary: entry.shortSummary,
                            fileName: Self.searchedFileName(of: entry)
                        ),
                        fingerprint: fingerprint
                    )
                }
                if stampsLinks, entry.sourceLink == nil, let link = SourceLink.webAddress(of: doc.transcript.sourceURL) {
                    links.append((entry, link))
                }
                return .init(
                    id: entry.id,
                    title: entry.title,
                    text: doc.transcript.text,
                    auxiliaryText: Self.searchAuxiliaryText(
                        notes: entry.segmentNotes, takeNotes: entry.takeNotes, transcript: doc.transcript,
                        aiTitle: entry.aiTitle, shortSummary: entry.shortSummary,
                        fileName: Self.searchedFileName(of: entry)
                    ),
                    boundaries: Self.segmentBoundaries(for: doc.transcript),
                    fingerprint: fingerprint
                )
            }
            return (entries: entries, unreadable: unreadable, links: links)
        }
        stampSourceLinks(rebuilt.links.map { ($0.entry, $0.link) })
        // One count, never one record per bundle: a library whose folder went unreadable would
        // otherwise write a line for every entry it holds.
        if rebuilt.unreadable > 0 {
            ParolaLog.notice(
                .libraryIndex,
                "bundles indexed on their title and notes alone",
                [.count: .int(rebuilt.unreadable)]
            )
        }
        if staleness.needsRebuild {
            await index.rebuild(entries: rebuilt.entries)
        } else {
            await index.reconcile(entries: rebuilt.entries, removing: staleness.removed)
        }
        return true
    }

    /// Bundles written before the manifest carried a digest pick one up here, once per store, in
    /// the background — a search must never wait on a library's worth of hashing.
    private func startSourceDigestBackfill(_ entries: [LibraryEntry]) {
        guard digestBackfillTask == nil else { return }
        let pending = entries.filter { $0.deletedAt == nil && $0.manifest.sourceDigest == nil }
        guard !pending.isEmpty else { return }
        digestBackfillTask = Task.detached(priority: .utility) { [weak self] in
            for entry in pending {
                guard !Task.isCancelled, let self else { return }
                guard let audio = ParolaDocument.audioURL(in: entry.bundleURL, manifest: entry.manifest),
                      let digest = await SourceDigest.digest(of: audio)
                else { continue }
                await self.stampSourceDigest(digest, for: entry)
            }
        }
    }

    /// A bundle written before the manifest kept the link learns it from its transcript the next time it is read for the index or opened.
    private nonisolated static func stampSourceLink(of entry: LibraryEntry, from transcript: Transcript) -> Bool {
        guard entry.sourceLink == nil, let link = SourceLink.webAddress(of: transcript.sourceURL) else { return false }
        return (try? ParolaDocument.updateManifest(at: entry.bundleURL) { $0.sourceLink = link }) != nil
    }

    /// Manifest writes stay on the actor, so they can't interleave with the digest backfill's on the same bundle.
    private func stampSourceLinks(_ pairs: [(LibraryEntry, String)]) {
        var stamped = false
        for (entry, link) in pairs {
            guard (try? ParolaDocument.updateManifest(at: entry.bundleURL) { manifest in
                if manifest.sourceLink == nil { manifest.sourceLink = link }
            }) != nil else { continue }
            _ = try? recacheEntry(at: entry.bundleURL, announcing: false)
            stamped = true
        }
        if stamped { announceManifestEdit() }
    }

    /// An extended attribute on the library folder, so the mark neither adds a file to the folder nor moves its modification date.
    private nonisolated static let linkBackfillAttribute = "app.parola.link-backfill-done"

    private nonisolated static func linkBackfillIsDone(in libraryURL: URL) -> Bool {
        getxattr(libraryURL.path, linkBackfillAttribute, nil, 0, 0, 0) >= 0
    }

    /// Links transcribed before the manifest kept them: one pass over the web entries with none, read from their transcripts, never again once it has run.
    private func startSourceLinkBackfill(_ entries: [LibraryEntry]) {
        guard role == .owner, linkBackfillTask == nil else { return }
        let folder = libraryURL
        guard !Self.linkBackfillIsDone(in: folder) else { return }
        let pending = entries.filter { $0.deletedAt == nil && $0.manifest.source == .web && $0.sourceLink == nil }
        linkBackfillTask = Task.detached(priority: .utility) { [weak self] in
            for entry in pending {
                guard !Task.isCancelled, let self else { return }
                await self.backfillSourceLink(of: entry)
            }
            await self?.markSourceLinkBackfillDone()
        }
    }

    private func backfillSourceLink(of entry: LibraryEntry) async {
        let url = entry.bundleURL
        let source = await offActorIO(qos: .utility) { (try? ParolaDocument.read(at: url))?.transcript.sourceURL }
        guard let link = SourceLink.webAddress(of: source) else { return }
        stampSourceLinks([(entry, link)])
    }

    private func markSourceLinkBackfillDone() {
        _ = setxattr(libraryURL.path, Self.linkBackfillAttribute, "1", 1, 0, 0)
    }

    func waitForSourceLinkBackfill() async {
        await linkBackfillTask?.value
    }

    private func stampSourceDigest(_ digest: String, for entry: LibraryEntry) {
        try? ParolaDocument.updateManifest(at: entry.bundleURL) { manifest in
            guard manifest.sourceDigest == nil else { return }
            manifest.sourceDigest = digest
        }
        _ = try? recacheEntry(at: entry.bundleURL)
    }

    func waitForSourceDigestBackfill() async {
        await digestBackfillTask?.value
    }

    private struct FolderScan: Sendable {
        let entries: [LibraryEntry]
        let bundleNames: Set<String>
    }

    private struct IndexScan: Sendable {
        let folder: FolderScan
        let fingerprints: [String: String]
        var entries: [LibraryEntry] { folder.entries }
    }

    /// Soft-deleted bundles stay on disk but leave the index, so the fingerprints the snapshot is
    /// measured against leave them out. `entries` holds the whole scan, for the list caches.
    private nonisolated func indexScan(at libraryURL: URL) -> IndexScan? {
        guard let scanned = scanEntries(at: libraryURL) else { return nil }
        return IndexScan(
            folder: scanned,
            fingerprints: Dictionary(
                scanned.entries.lazy
                    .filter { $0.deletedAt == nil }
                    .map { ($0.id, Self.bundleFingerprint($0.bundleURL)) },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    /// The transcript's size and modification time. A bundle written straight into the library
    /// folder never passes through `index`, so the snapshot is checked against the files themselves.
    /// Indexed manifest fields — the card's title and summary, segment notes — do not move it: they
    /// live outside transcript.json, so a lost index write over them reads as up to date.
    nonisolated static func bundleFingerprint(_ bundleURL: URL) -> String {
        let url = bundleURL.appendingPathComponent("transcript.json")
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let modified = values?.contentModificationDate else { return "absent" }
        return "\(Int(modified.timeIntervalSince1970 * 1000))-\(values?.fileSize ?? 0)"
    }

    private func primeCaches() async {
        let url = libraryURL
        // A mutation landing during the off-actor scan would cache pre-mutation state, so retry under the new epoch; the on-actor last resort stalls every caller and only exists to terminate.
        for _ in 0..<8 {
            let epoch = listCacheEpoch
            let stamp = Self.folderStamp(of: url)
            let scan = await offActorIO { [self] in scanEntries(at: url) }
            if epoch == listCacheEpoch {
                if let scan { applyScan(scan, folderStamp: stamp) }
                return
            }
        }
        let stamp = Self.folderStamp(of: url)
        if let scan = scanEntries(at: url) { applyScan(scan, folderStamp: stamp) }
    }

    /// Read before the scan it belongs to, so a write landing during the scan still reads as a change.
    nonisolated static func folderStamp(of url: URL) -> Date? {
        // A link has a date of its own, which stays when the folder behind it changes.
        modificationDate(of: url.resolvingSymlinksInPath())
    }

    /// Whether another process added, removed or renamed a bundle since this store last listed the folder.
    /// The store's own writes and anything else at the root don't count. One stat while the folder's date
    /// stays put, one listing when it moved; false before the first listing, which reads the folder anyway.
    public func folderChangedElsewhere() -> Bool {
        guard let bundleNames else { return false }
        let stamp = Self.folderStamp(of: libraryURL)
        if stamp != nil, stamp == bundleNamesStamp { return false }
        guard let listed = Self.listedBundleNames(in: libraryURL) else { return false }
        guard listed == bundleNames else { return true }
        bundleNamesStamp = stamp
        return false
    }

    private func folderDateMoved() -> Bool {
        guard let folderStamp else { return false }
        return Self.folderStamp(of: libraryURL) != folderStamp
    }

    /// Listed by path: by URL a folder that is a link fails, and a link is how a library gets onto another disk.
    private nonisolated static func contents(of libraryURL: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(atPath: libraryURL.path).map {
            libraryURL.appendingPathComponent($0, isDirectory: isBundleName($0))
        }
    }

    /// nil when the folder is there but would not list.
    private nonisolated static func listedBundleNames(in libraryURL: URL) -> Set<String>? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: libraryURL.path) else {
            return fm.fileExists(atPath: libraryURL.path) ? nil : []
        }
        return Set(names.lazy.filter(isBundleName))
    }

    private nonisolated static func isBundleName(_ name: String) -> Bool {
        name.hasSuffix(".parola")
    }

    /// For a store beside the one that writes the library, such as the MCP server's: forgets what it
    /// read when another process has changed an entry or the search index since the last call. Two
    /// stats when nothing moved. True when it dropped anything.
    @discardableResult
    public func reloadIfChangedElsewhere() async -> Bool {
        var snapshotMoved = false
        if role == .reader {
            let snapshot = Self.modificationDate(of: Self.indexDirectory(in: libraryURL).appendingPathComponent("manifest.json"))
            snapshotMoved = snapshot != seenSnapshotStamp
            seenSnapshotStamp = snapshot
        }
        guard folderDateMoved() || snapshotMoved else { return false }
        dropCaches()
        let index = searchIndex
        if snapshotMoved, indexReadyTask != nil, await !index.refreshFromSnapshot(), index === searchIndex {
            replaceSearchIndex()
        }
        return true
    }

    /// A fresh reader index that loads the snapshot on its next use, caught up by the next reader of it.
    func replaceSearchIndex() {
        searchIndex = LibrarySearchIndex(readingSnapshotIn: Self.indexDirectory(in: libraryURL))
        searchIndexNeedsCheck = true
    }

    private nonisolated static func indexDirectory(in libraryURL: URL) -> URL {
        libraryURL.appendingPathComponent(".search-index", isDirectory: true)
    }

    private nonisolated static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// After this store adds or removes a bundle, the folder's new date is its own, unless it had already moved before.
    func adoptFolderStamp(ifUnchangedFrom before: Date?) {
        guard folderStamp != nil, folderStamp == before else { return }
        folderStamp = Self.folderStamp(of: libraryURL)
    }

    private func applyScan(_ scan: FolderScan, folderStamp stamp: Date?) {
        folderStamp = stamp
        bundleNames = scan.bundleNames
        bundleNamesStamp = stamp
        cachedActive = scan.entries
            .filter { $0.deletedAt == nil }
            .sorted { $0.createdAt > $1.createdAt }
        cachedDeleted = scan.entries
            .filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    /// nil when the directory is there but its listing failed — a caller that writes an authoritative
    /// index off this scan must not read that as an empty library.
    private nonisolated func scanEntries(at libraryURL: URL) -> FolderScan? {
        guard let contents = try? Self.contents(of: libraryURL) else {
            guard FileManager.default.fileExists(atPath: libraryURL.path) else { return FolderScan(entries: [], bundleNames: []) }
            if !listingFailureLogged.withLock({ let seen = $0; $0 = true; return seen }) {
                ParolaLog.error(.library, "library folder could not be listed")
            }
            return nil
        }
        listingFailureLogged.withLock { $0 = false }
        let decoder = Self.manifestDecoder()
        let bundles = contents.filter { $0.pathExtension == "parola" }
        return FolderScan(
            entries: bundles.compactMap { try? makeEntry(bundleURL: $0, decoder: decoder) },
            bundleNames: Set(contents.lazy.map(\.lastPathComponent).filter(Self.isBundleName))
        )
    }

    /// Where the entry's bundle is, or would be. An id with a slash could name a bundle outside the library, so it names no entry.
    nonisolated func bundle(_ id: LibraryEntry.ID) throws -> URL {
        // By byte, as the file system splits a path: a combining mark after a slash hides that slash from Character.
        guard !id.utf8.contains(UInt8(ascii: "/")) else { throw LibraryError.notFound(id) }
        return libraryURL.appendingPathComponent("\(id).parola", isDirectory: true)
    }

    public func load(_ id: LibraryEntry.ID) async throws -> LoadedEntry {
        let bundleURL = try bundle(id)
        if let cached = cachedLoaded.value(for: id) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        var doc = try await decodedDocument(id: id, at: bundleURL)
        // Bundles written before the manifest carried a duration learn it the first time
        // they're opened, so the library list fills in instead of staying blank forever.
        if role == .owner, doc.manifest.durationSeconds == nil,
           let duration = doc.transcript.durationSeconds, duration > 0 {
            try? ParolaDocument.updateManifest(at: bundleURL) { $0.durationSeconds = duration }
            announceManifestEdit()
        }
        if let measured = doc.manifest.durationSeconds, measured > 0 {
            doc.transcript.durationSeconds = measured
        }
        if role == .owner, doc.manifest.audioDeletedAt != nil {
            await offActorIO { Self.removeMedia(in: bundleURL) }
        }
        if role == .owner, doc.manifest.sourceLink == nil,
           let link = SourceLink.webAddress(of: doc.transcript.sourceURL) {
            try? ParolaDocument.updateManifest(at: bundleURL) { $0.sourceLink = link }
            announceManifestEdit()
        }
        let entry = try makeEntry(bundleURL: bundleURL)
        let loaded = LoadedEntry(entry: entry, document: doc)
        cachedLoaded.insert(loaded, for: id)
        return loaded
    }

    /// Off the actor because a long transcript is megabytes of JSON; a mutation landing mid-decode would hand back pre-mutation content, so retry when this bundle's generation moved, as `primeCaches` does with the epoch, with the same on-actor last resort to terminate.
    private func decodedDocument(id: LibraryEntry.ID, at bundleURL: URL) async throws -> ParolaDocument {
        for _ in 0..<8 {
            let generation = (storeGeneration, bundleGenerations[id, default: 0])
            let doc = try await offActorThrowingIO { [didDecodeDocument] in
                let decoded = try Self.readCleanedDocument(at: bundleURL)
                didDecodeDocument?()
                return decoded
            }
            if generation == (storeGeneration, bundleGenerations[id, default: 0]) { return doc }
        }
        return try Self.readCleanedDocument(at: bundleURL)
    }

    /// For a write that starts from disk: `setDurationSeconds` corrects the manifest alone, and
    /// `updateTranscript` would copy transcript.json's old length back over it.
    nonisolated static func readStoredTranscript(at bundleURL: URL) throws -> Transcript {
        let document = try readCleanedDocument(at: bundleURL)
        var transcript = document.transcript
        if let measured = document.manifest.durationSeconds, measured > 0 {
            transcript.durationSeconds = measured
        }
        return transcript
    }

    private nonisolated static func readCleanedDocument(at bundleURL: URL) throws -> ParolaDocument {
        var doc = try ParolaDocument.read(at: bundleURL)
        // Entries written before the blank-drop moved to assembly time still carry silent VAD
        // chunks as empty rows. The surviving ids stay as they are: `segmentNotes` is keyed by them.
        doc.transcript.segments = doc.transcript.segments.droppingBlankText()
        return doc
    }

    /// The newest active entry imported from these exact bytes. Recently Deleted entries don't
    /// count — the user already threw that copy away.
    public func findEntry(digest: String) async -> LibraryEntry? {
        guard !digest.isEmpty else { return nil }
        if cachedActive == nil { await primeCaches() }
        return (cachedActive ?? []).first { $0.manifest.sourceDigest == digest }
    }

    /// Whether any entry, in the library or in Recently Deleted, was made from these exact bytes.
    public func hasEntry(digest: String) async -> Bool {
        guard !digest.isEmpty else { return false }
        if cachedActive == nil || cachedDeleted == nil { await primeCaches() }
        return ((cachedActive ?? []) + (cachedDeleted ?? [])).contains { $0.manifest.sourceDigest == digest }
    }

    /// The rows a CSV import counts as already here, Recently Deleted included: every entry's own id, and the row each imported entry came from.
    public func knownRows() async -> MeetingCSV.KnownRows {
        if cachedActive == nil || cachedDeleted == nil { await primeCaches() }
        var known = MeetingCSV.KnownRows()
        for entry in (cachedActive ?? []) + (cachedDeleted ?? []) {
            known.insert(entry)
        }
        return known
    }

    /// A take saved without words has no length of its own, so the card and Statistics read it from the audio.
    nonisolated static func measuringUntranscribed(_ transcript: Transcript, audio: URL?) async -> Transcript {
        guard transcript.segments.isEmpty, transcript.durationSeconds == nil, let audio else { return transcript }
        let seconds = await AsyncTimeout.run(FileReadDeadline.header) { await FileAudioSource(url: audio).estimatedDuration() }
        guard let seconds = seconds ?? nil, seconds.isFinite, seconds > 0 else { return transcript }
        var measured = transcript
        measured.durationSeconds = seconds
        return measured
    }

    /// A file somebody named keeps that name as its title, so the AI one doesn't take its place.
    public func add(
        transcript: Transcript,
        audioSource: URL?,
        category: EntryCategory = .transcription,
        title: String? = nil,
        titleSource: TitleSource? = nil,
        sourceDigest: String? = nil,
        source: EntrySource? = nil,
        consumesAudio: Bool = false,
        takeMarkers: [TimeInterval]? = nil,
        takeMarkerLabels: [String?]? = nil,
        takeNotes: [TakeNote] = [],
        sourceAppBundleID: String? = nil,
        folderID: UUID? = nil,
        conversationSpeakers: [String]? = nil,
        speakerCandidates: [SpeakerCandidate]? = nil,
        imported: ImportedEntry? = nil,
        startedAt: Date? = nil,
        isFullTranscription: Bool = false,
        isLiveText: Bool = false
    ) async throws -> LibraryEntry {
        let transcript = await Self.measuringUntranscribed(transcript, audio: audioSource)
        let ownersName = title?.isEmpty != false && (source ?? .file) == .file && category != .dictation
            ? audioSource.map(\.lastPathComponent).flatMap { OwnersFileName.isOwners($0) ? ($0 as NSString).deletingPathExtension : nil } : nil
        let name = uniqueEntryName(at: Date())
        let bundleURL = libraryURL.appendingPathComponent(name)
        let target = bundleURL.appendingPathExtension("parola")
        let stampBefore = Self.folderStamp(of: libraryURL)
        let digest = await resolvedDigest(sourceDigest, for: audioSource)
        #if os(macOS)
        let keptCopy = audioSource.flatMap { PlaybackCopy.keptCopy(for: $0) }
        #endif
        var cancelled = false
        do {
            // Off the actor: writing the bundle copies the source media, which can take seconds for long
            // recordings and would stall every other library call on this actor.
            try await offActorThrowingIO { [didWriteBundle] in
                _ = try ParolaDocument.write(
                    transcript: transcript,
                    audioURL: audioSource,
                    to: bundleURL,
                    category: category,
                    titleOverride: ownersName ?? title,
                    titleSource: ownersName == nil ? titleSource : .source,
                    sourceDigest: digest,
                    entrySource: source,
                    movesAudio: consumesAudio,
                    takeMarkers: takeMarkers,
                    takeMarkerLabels: takeMarkerLabels,
                    takeNotes: takeNotes,
                    sourceAppBundleID: sourceAppBundleID,
                    folderID: folderID,
                    conversationSpeakers: conversationSpeakers,
                    speakerCandidates: speakerCandidates,
                    imported: imported,
                    startedAt: startedAt,
                    isFullTranscription: isFullTranscription,
                    isLiveText: isLiveText
                )
                didWriteBundle?()
            }
        } catch is CancellationError {
            // A bundle already on disk is listed and indexed before the cancel is reported: the caches
            // are memoized, so skipping the bookkeeping would hide it until the next launch.
            guard FileManager.default.fileExists(atPath: target.path) else { throw CancellationError() }
            cancelled = true
        }
        bundleNames?.insert(target.lastPathComponent)
        if cancelled {
            invalidateListCaches()
            // Best effort from here: the caller matches on CancellationError, so a manifest read
            // that fails must not surface as a different error.
            if let entry = try? makeEntry(bundleURL: target) {
                await indexEntry(entry, transcript: transcript)
            }
            throw CancellationError()
        }
        let entry: LibraryEntry
        do {
            entry = try makeEntry(bundleURL: target)
        } catch {
            invalidateListCaches()
            throw error
        }
        #if os(macOS)
        if let keptCopy, let media = ParolaDocument.audioURL(in: target, manifest: entry.manifest) {
            await offActorIO { PlaybackCopy.adopt(keptCopy, into: media) }
        }
        #endif
        patchCaches(with: entry, aheadOfTies: true)
        adoptFolderStamp(ifUnchangedFrom: stampBefore)
        // The caller is about to open what it just saved; it shouldn't have to decode it back.
        var stored = transcript
        stored.segments = stored.segments.droppingBlankText()
        let document = ParolaDocument(
            transcript: stored,
            audioURL: ParolaDocument.audioURL(in: target, manifest: entry.manifest),
            manifest: entry.manifest
        )
        cachedLoaded.insert(LoadedEntry(entry: entry, document: document), for: entry.id)
        await indexEntry(entry, transcript: transcript)
        return entry
    }

    /// The caller's digest when it already hashed the file to check for a duplicate, otherwise one
    /// taken here. A hash that can't be had leaves the bundle without one for the backfill to fill.
    private func resolvedDigest(_ provided: String?, for audioSource: URL?) async -> String? {
        if let provided { return provided }
        guard let audioSource else { return nil }
        return await SourceDigest.digest(of: audioSource)
    }

    /// A bundle from outside carries a folder ID that means nothing here, so the copy is filed in `folderID` or nowhere;
    /// its name suggestions were read on another library's transcript and go too.
    public func adopt(parolaBundle url: URL, folderID: UUID? = nil) async throws -> LibraryEntry {
        let sourceTranscript = try await offActorThrowingIO { try ParolaDocument.read(at: url).transcript }
        let name = uniqueEntryName(at: Date())
        let target = libraryURL.appendingPathComponent("\(name).parola")
        // Stage under a .tmp name: the copy runs off the actor, so a concurrent list scan
        // would otherwise see (and cache) the half-copied bundle.
        let staging = target.appendingPathExtension("tmp")
        let fm = FileManager.default
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        do {
            // Off the actor: bundle copies can be multi-GB and would stall every other library call.
            try await offActorThrowingIO {
                try FileManager.default.copyItem(at: url, to: staging)
                try ParolaDocument.removeLinks(in: staging)
                _ = try ParolaDocument.readTranscriptText(at: staging)
                try ParolaDocument.updateManifest(at: staging) { manifest in
                    manifest.folderID = folderID
                    manifest.speakerNameSuggestions = nil
                }
                try FileManager.default.moveItem(at: staging, to: target)
            }
        } catch is CancellationError {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: target)
            throw CancellationError()
        } catch {
            ParolaLog.error(.library, "adopting a bundle failed and was rolled back", [.error: .error(error)])
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: target)
            throw error
        }
        bundleNames?.insert(target.lastPathComponent)
        invalidateListCaches()
        let entry = try makeEntry(bundleURL: target)
        await indexEntry(entry, transcript: sourceTranscript)
        return entry
    }

    /// A trashed entry stays out of search and Spotlight, even when a late write lands in its bundle.
    func indexEntry(_ entry: LibraryEntry, transcript: Transcript) async {
        guard entry.deletedAt == nil else { return }
        if role == .owner, Self.stampSourceLink(of: entry, from: transcript) {
            _ = try? recacheEntry(at: entry.bundleURL)
        }
        let text = transcript.text
        if keepsSearchIndexCurrent {
            await readySearchIndex().index(
                id: entry.id,
                title: entry.title,
                text: text,
                auxiliaryText: Self.searchAuxiliaryText(
                    notes: entry.segmentNotes, takeNotes: entry.takeNotes, transcript: transcript,
                    aiTitle: entry.aiTitle, shortSummary: entry.shortSummary,
                    fileName: Self.searchedFileName(of: entry)
                ),
                boundaries: Self.segmentBoundaries(for: transcript),
                fingerprint: Self.bundleFingerprint(entry.bundleURL),
                createdAt: entry.createdAt
            )
        }
        guard let extraIndexer else { return }
        let title = entry.title
        enqueueExtraIndexerWork { [id = entry.id, createdAt = entry.createdAt] in
            await extraIndexer.index(id: id, title: title, text: text, createdAt: createdAt)
        }
    }

    /// Extra-indexer calls run FIFO on a background chain: CoreSpotlight's XPC can stall
    /// indefinitely (observed on ad-hoc dev builds), and a best-effort mirror index must
    /// never block the library write path.
    private func enqueueExtraIndexerWork(_ work: @escaping @Sendable () async -> Void) {
        extraIndexerJobs?.yield(work)
    }

    func waitForExtraIndexer() async {
        guard let extraIndexerJobs else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            extraIndexerJobs.yield { cont.resume() }
        }
    }

    /// Whether the store mirrors its entries into another index, such as Spotlight.
    public nonisolated var hasExtraIndexer: Bool { extraIndexerJobs != nil }

    nonisolated static func extraIndexerPassMarkerURL(in libraryURL: URL) -> URL {
        indexDirectory(in: libraryURL).appendingPathComponent("spotlight-full-text")
    }

    /// Entries Spotlight indexed before it held the whole text keep their short excerpt until this pass rewrites them. The owner runs it once per library folder, an entry at a time on the extra-indexer chain, and the marker goes in last, so a pass cut short by a quit runs again.
    public func catchUpExtraIndexer() async {
        guard role == .owner, let extraIndexer, !extraIndexerPassStarted else { return }
        extraIndexerPassStarted = true
        let marker = Self.extraIndexerPassMarkerURL(in: libraryURL)
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let entries = await list()
        guard cachedActive != nil else { return }
        for entry in entries {
            let bundleURL = entry.bundleURL
            enqueueExtraIndexerWork { [id = entry.id, title = entry.title, createdAt = entry.createdAt] in
                guard let text = await offActorIO(qos: .utility, { try? ParolaDocument.readTranscriptText(at: bundleURL) }) else { return }
                await extraIndexer.index(id: id, title: title, text: text, createdAt: createdAt)
            }
        }
        enqueueExtraIndexerWork {
            await offActorIO(qos: .utility) { try? Data().write(to: marker) }
        }
    }

    /// Where each segment lands in `Transcript.text`, over the blank-dropped list `load` hands the app, so a hit's `segmentIndex` addresses the transcript the app actually holds.
    static func segmentBoundaries(for transcript: Transcript) -> [LibrarySearchIndex.SegmentBoundary] {
        var boundaries: [LibrarySearchIndex.SegmentBoundary] = []
        boundaries.reserveCapacity(transcript.segments.count)
        var offset = 0
        var last = ""
        for segment in transcript.segments {
            let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            offset += ScriptSpacing.separator(between: last, and: trimmed).count
            last = trimmed
            boundaries.append(.init(textOffset: offset, seconds: segment.start))
            offset += trimmed.count
        }
        return boundaries
    }

    /// `transcript` is nil for a bundle whose transcript is unreadable; its manifest notes still index.
    static func searchAuxiliaryText(
        notes: [String: String],
        takeNotes: [TakeNote] = [],
        transcript: Transcript?,
        aiTitle: String?,
        shortSummary: String?,
        fileName: String? = nil
    ) -> String {
        var parts: [String] = []
        if let aiTitle, !aiTitle.isEmpty { parts.append(aiTitle) }
        if let shortSummary, !shortSummary.isEmpty { parts.append(shortSummary) }
        if let summary = transcript?.summary?.text, !summary.isEmpty { parts.append(summary) }
        parts.append(contentsOf: notes.sorted { $0.key < $1.key }.map(\.value))
        parts.append(contentsOf: takeNotes.map(\.text))
        parts.append(contentsOf: transcript?.uniqueSpeakers ?? [])
        if let fileName, !fileName.isEmpty { parts.append(fileName) }
        return parts.joined(separator: "\n")
    }

    /// Only an imported file's name is the user's own; a take or a link keeps the name of a working file.
    static func searchedFileName(of entry: LibraryEntry) -> String? {
        entry.manifest.source == .file ? entry.manifest.originalAudioName : nil
    }

    func deindexEntry(id: String) async {
        if keepsSearchIndexCurrent {
            await readySearchIndex().remove(id)
        }
        guard let extraIndexer else { return }
        enqueueExtraIndexerWork {
            await extraIndexer.deindex(id: id)
        }
    }

    /// Overwrites the transcript.json inside an existing bundle, bumps the manifest `updatedAt`,
    /// and (when `reindex` is true) re-indexes the entry so search and Spotlight reflect the edited text.
    /// Pass `reindex: false` for timing-only nudges where segment text is unchanged — saves the index hop.
    /// `favorites` and `notes`, keyed by segment id, replace the manifest's in the same update, for an edit that renumbered the segments they hang off.
    /// `expectingContent`, when given, is the content the transcript was loaded from; a write made from other content throws ``LibraryError/staleContent(_:)``.
    public func updateTranscript(
        _ transcript: Transcript,
        for id: LibraryEntry.ID,
        at now: Date = Date(),
        reindex: Bool = true,
        favorites: Set<Int>? = nil,
        notes: [Int: String]? = nil,
        expectingContent: ContentStamp? = nil
    ) async throws {
        try await writeTranscript(
            transcript, for: id, at: now, reindex: reindex, favorites: favorites, notes: notes, expectingContent: expectingContent
        ) { _ in }
    }

    /// `stamping` changes the manifest in the write that goes with the words, so a crash can't leave them under the mark of the ones they replaced.
    private func writeTranscript(
        _ transcript: Transcript,
        for id: LibraryEntry.ID,
        at now: Date = Date(),
        reindex: Bool = true,
        favorites: Set<Int>? = nil,
        notes: [Int: String]? = nil,
        expectingContent: ContentStamp? = nil,
        stamping: (inout ParolaDocument.Manifest) -> Void
    ) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        if let expectingContent, try makeEntry(bundleURL: bundleURL).manifest.contentID != expectingContent.id {
            throw LibraryError.staleContent(id)
        }
        let transcriptURL = bundleURL.appendingPathComponent("transcript.json")
        cachedLoaded.remove(id)
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(transcript)
            try data.write(to: transcriptURL, options: .atomic)
            try ParolaDocument.updateManifest(at: bundleURL) { manifest in
                manifest.updatedAt = now
                manifest.wordCount = transcript.wordCount
                if let duration = transcript.durationSeconds, duration > 0 {
                    manifest.durationSeconds = duration
                }
                if let favorites { manifest.favoriteSegments = favorites.sorted() }
                if let notes {
                    manifest.segmentNotes = Dictionary(
                        notes.map { (String($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }
                    )
                }
                stamping(&manifest)
            }
        } catch {
            // transcript.json lands before the manifest, so a throw in between puts disk ahead of memory.
            ParolaLog.error(.library, "transcript write left disk ahead of memory", [.error: .error(error)])
            invalidateListCaches()
            throw error
        }
        let entry = try recacheEntry(at: bundleURL)
        if reindex {
            await indexEntry(entry, transcript: transcript)
        } else if keepsSearchIndexCurrent {
            // transcript.json still moved, and the snapshot's fingerprint has to follow or the
            // next launch reads the newer file as a stale entry and indexes it again.
            await readySearchIndex().refreshFingerprint(Self.bundleFingerprint(entry.bundleURL), for: entry.id)
        }
    }

    /// Changes the entry's transcript in place and returns what it holds afterwards. The read is repeated
    /// when an edit lands during its decode, and the transform and the write run with nothing suspended
    /// between them, so no edit is reverted; a transform that changes nothing writes nothing.
    @discardableResult
    public func mutateTranscript(
        for id: LibraryEntry.ID,
        reindex: Bool = true,
        _ transform: @Sendable (inout Transcript) -> Void
    ) async throws -> Transcript {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        let stored = try await storedTranscript(id: id, at: bundleURL)
        var transcript = stored
        transform(&transcript)
        guard transcript != stored else { return stored }
        try await updateTranscript(transcript, for: id, reindex: reindex)
        return transcript
    }

    /// What a person can change in an entry, read from what is stored.
    public func edits(of id: LibraryEntry.ID) async throws -> EntryEdits {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        return EntryEdits(try await decodedDocument(id: id, at: bundleURL))
    }

    /// Replaces the transcript only while the entry still holds exactly `expected`, so an edit that reached the store another way is never overwritten. False when something changed.
    /// `carryingWork` is for a caller that keeps no previous transcript: the summary, chapters, action items and chat stay, and line notes and favorites move to the new segments at their moments.
    @discardableResult
    public func replaceTranscript(
        of id: LibraryEntry.ID, with transcript: Transcript, ifStill expected: EntryEdits, carryingWork: Bool = false
    ) async throws -> Bool {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        let stored = try await decodedDocument(id: id, at: bundleURL)
        guard EntryEdits(stored) == expected else { return false }
        try Self.dropFullTranscription(at: bundleURL)
        guard carryingWork else {
            try await writeTranscript(transcript, for: id) { $0.liveText = nil }
            return true
        }
        var transcript = transcript
        transcript.summary = transcript.summary ?? stored.transcript.summary
        transcript.chapters = transcript.chapters ?? stored.transcript.chapters
        transcript.actionItems = transcript.actionItems ?? stored.transcript.actionItems
        transcript.chatHistory = transcript.chatHistory ?? stored.transcript.chatHistory
        try await writeTranscript(transcript, for: id, notes: expected.notes(movedTo: transcript.segments)) { $0.liveText = nil }
        try setFavoriteSegments(expected.favorites(movedTo: transcript.segments, markers: stored.manifest.takeMarkers ?? []), for: id)
        return true
    }

    /// The decode happens off the actor, so mutations of one bundle queue here to apply in the order they were issued.
    func beginMutation(of id: LibraryEntry.ID) async {
        guard mutationTurns[id] != nil else {
            mutationTurns[id] = []
            return
        }
        await withCheckedContinuation { mutationTurns[id, default: []].append($0) }
    }

    func endMutation(of id: LibraryEntry.ID) {
        guard var waiting = mutationTurns[id], !waiting.isEmpty else {
            mutationTurns[id] = nil
            return
        }
        let next = waiting.removeFirst()
        mutationTurns[id] = waiting
        next.resume()
    }

    var heldMutationTurnCount: Int { mutationTurns.count }

    var queuedMutationCount: Int { mutationTurns.values.reduce(0) { $0 + $1.count } }

    /// Not cancellable, so a write the caller asked for still lands; reads again when this bundle was written meanwhile.
    func storedTranscript(id: LibraryEntry.ID, at bundleURL: URL) async throws -> Transcript {
        for _ in 0..<8 {
            let generation = (storeGeneration, bundleGenerations[id, default: 0])
            let stored = await offActorIO { [didDecodeDocument] in
                let decoded = Result { try Self.readStoredTranscript(at: bundleURL) }
                didDecodeDocument?()
                return decoded
            }
            let transcript = try stored.get()
            if generation == (storeGeneration, bundleGenerations[id, default: 0]) { return transcript }
        }
        return try Self.readStoredTranscript(at: bundleURL)
    }

    // MARK: - Previous transcript

    /// Writes `transcript` in place of the entry's with its model and language, as Transcribe Again does, and keeps the one
    /// it replaces beside it with the model, language and date it was made with, until `restorePreviousTranscript` or `discardPreviousTranscript`.
    /// Only the last one replaced is kept, and only if it has words.
    public func replaceTranscriptKeepingPrevious(
        _ transcript: Transcript, for id: LibraryEntry.ID, transcribedAt: Date = Date()
    ) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        let replaced = try await storedTranscript(id: id, at: bundleURL)
        let manifest = try makeEntry(bundleURL: bundleURL).manifest
        try Self.dropFullTranscription(at: bundleURL)
        try await writeTranscript(transcript, for: id) { $0.liveText = nil }
        var stamp: PreviousTranscriptStamp?
        if replaced.wordCount > 0 {
            do {
                try await offActorThrowingIO { try PreviousTranscriptFile.write(replaced, in: bundleURL) }
                stamp = PreviousTranscriptStamp(
                    modelName: manifest.modelName, language: manifest.language,
                    transcribedAt: manifest.transcribedAt ?? manifest.createdAt,
                    isLiveText: manifest.liveText == nil ? nil : true
                )
            } catch {
                ParolaLog.error(.library, "replaced transcript could not be kept", [.error: .error(error)])
            }
        }
        if stamp == nil { PreviousTranscriptFile.remove(in: bundleURL) }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.modelName = transcript.modelName
            manifest.language = transcript.language
            manifest.transcribedAt = transcribedAt
            manifest.previousTranscript = stamp
        }
        try recacheEntry(at: bundleURL)
    }

    /// The transcript the last Transcribe Again replaced, as it is kept; nil when none is.
    public func previousTranscript(of id: LibraryEntry.ID) async throws -> Transcript? {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        guard try makeEntry(bundleURL: bundleURL).manifest.previousTranscript != nil else { return nil }
        return try await offActorThrowingIO { try PreviousTranscriptFile.read(in: bundleURL) }
    }

    /// Puts the kept transcript back in place of the one that replaced it, with its model, language and date, and stops
    /// keeping it. Returns the transcript it took out and when that was made, or nil when none is kept.
    @discardableResult
    public func restorePreviousTranscript(of id: LibraryEntry.ID) async throws -> (replaced: Transcript, transcribedAt: Date)? {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        let manifest = try makeEntry(bundleURL: bundleURL).manifest
        guard let stamp = manifest.previousTranscript,
              let kept = try await offActorThrowingIO({ try PreviousTranscriptFile.read(in: bundleURL) }) else { return nil }
        let replaced = try await storedTranscript(id: id, at: bundleURL)
        try Self.dropFullTranscription(at: bundleURL)
        try await writeTranscript(kept, for: id) { $0.liveText = stamp.isLiveText == true ? LiveTextStamp() : nil }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.modelName = stamp.modelName
            manifest.language = stamp.language
            manifest.transcribedAt = stamp.transcribedAt == manifest.createdAt ? nil : stamp.transcribedAt
            manifest.previousTranscript = nil
        }
        PreviousTranscriptFile.remove(in: bundleURL)
        try recacheEntry(at: bundleURL)
        return (replaced, manifest.transcribedAt ?? manifest.createdAt)
    }

    /// Stops keeping the replaced transcript. Returns it with its stamp, so the choice can be undone, or nil when none is kept.
    @discardableResult
    public func discardPreviousTranscript(of id: LibraryEntry.ID) async throws -> (transcript: Transcript, stamp: PreviousTranscriptStamp)? {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        guard let stamp = try makeEntry(bundleURL: bundleURL).manifest.previousTranscript else { return nil }
        let kept = try await offActorThrowingIO { try PreviousTranscriptFile.read(in: bundleURL) }
        try ParolaDocument.updateManifest(at: bundleURL) { $0.previousTranscript = nil }
        PreviousTranscriptFile.remove(in: bundleURL)
        try recacheEntry(at: bundleURL)
        return kept.map { ($0, stamp) }
    }

    /// Keeps `transcript` beside the entry again as the one its transcript replaced, as `discardPreviousTranscript` found it.
    public func keepPreviousTranscript(_ transcript: Transcript, stamp: PreviousTranscriptStamp, for id: LibraryEntry.ID) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        try await offActorThrowingIO { try PreviousTranscriptFile.write(transcript, in: bundleURL) }
        try ParolaDocument.updateManifest(at: bundleURL) { $0.previousTranscript = stamp }
        try recacheEntry(at: bundleURL)
    }

    /// What vouched for the old transcript goes before another one, or other audio, takes its place: a crash between the two leaves nothing vouched for.
    private nonisolated static func dropFullTranscription(at bundleURL: URL) throws {
        try ParolaDocument.updateManifestIfChanged(at: bundleURL) { $0.fullTranscriptionWords = nil }
    }

    /// Re-stamps the engine and language on an entry the user transcribed again. `updateTranscript`
    /// leaves them alone, so without this the rows keep naming the model of the run that was replaced.
    /// `isFullTranscription` says the new transcript, saved by now, holds all of the entry's audio in the language spoken.
    public func setTranscriptionDetails(
        modelName: String, language: String, isFullTranscription: Bool = false, for id: LibraryEntry.ID
    ) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.modelName = modelName
            manifest.language = language
            manifest.fullTranscriptionWords = isFullTranscription ? manifest.wordCount : nil
            manifest.liveText = nil
        }
        try recacheEntry(at: bundleURL)
    }

    /// Replaces a title the app stored, such as a take's, without marking it as one the user typed.
    @discardableResult
    public func replaceStoredTitle(_ title: String, for id: LibraryEntry.ID) async throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try recacheEntry(at: bundleURL) }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.title = trimmed
        }
        let entry = try recacheEntry(at: bundleURL)
        if let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
        return entry
    }

    /// Changes the category of an entry.
    public func setCategory(_ category: EntryCategory, for id: LibraryEntry.ID) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.category = category
        }
        try recacheEntry(at: bundleURL)
    }

    /// Files entries in a folder, or out of every folder with nil. One manifest write and recache per
    /// entry that isn't already there, one announce for the call. Returns the IDs it changed; an ID the
    /// library no longer holds is skipped.
    @discardableResult
    public func setFolder(_ folderID: UUID?, for ids: [LibraryEntry.ID]) throws -> [LibraryEntry.ID] {
        var changed: [LibraryEntry.ID] = []
        defer { if !changed.isEmpty { announceManifestEdit() } }
        for id in ids {
            guard let bundleURL = try? bundle(id), FileManager.default.fileExists(atPath: bundleURL.path) else { continue }
            let wrote = try ParolaDocument.updateManifestIfChanged(at: bundleURL) { $0.folderID = folderID }
            guard wrote else { continue }
            changed.append(id)
            try recacheEntry(at: bundleURL, announcing: false)
        }
        return changed
    }

    /// Toggles or sets the pinned flag on an entry.
    public func setPinned(_ pinned: Bool, for id: LibraryEntry.ID) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.pinned = pinned
        }
        try recacheEntry(at: bundleURL)
    }

    /// Keeps these guests of a calendar event as the names offered first for the entry's speakers, in place of the ones it had.
    public func setSpeakerCandidates(_ candidates: [SpeakerCandidate], for id: LibraryEntry.ID) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.speakerCandidates = candidates.isEmpty ? nil : candidates
        }
        try recacheEntry(at: bundleURL)
    }

    /// Renames an entry's display title by storing it in the manifest's `title` field,
    /// then re-indexes so search matches the new title.
    public func renameEntry(_ id: LibraryEntry.ID, to newName: String) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.title = trimmed
            manifest.titleSource = .user
        }
        let entry = try recacheEntry(at: bundleURL)
        if let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
    }

    /// Puts back a title together with how it was set, as undoing a rename needs; a nil title shows the file's name again.
    public func restoreTitle(_ title: String?, source: TitleSource?, for id: LibraryEntry.ID) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.title = title
            manifest.titleSource = source
        }
        let entry = try recacheEntry(at: bundleURL)
        if let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
    }

    /// Shows `translation` on the entry, keeping the one shown before when it is in another language; nil drops the
    /// shown one and shows the one before it. Translations are not searchable, so this write skips the index.
    public func setTranslation(_ translation: TranscriptTranslation?, for id: LibraryEntry.ID) async throws {
        try await mutateTranscript(for: id, reindex: false) { transcript in
            if let translation {
                transcript.showTranslation(translation)
            } else {
                transcript.removeShownTranslation()
            }
        }
    }

    /// Replaces the entry's chat. Chat is not searchable, so this write skips the index.
    public func setChatHistory(_ history: [ChatMessage]?, for id: LibraryEntry.ID) async throws {
        try await mutateTranscript(for: id, reindex: false) { transcript in
            transcript.chatHistory = history
            transcript.clearStaleAfterTrim(.chat)
        }
    }

    /// Replaces the entry's chapters, and the copy its summary keeps, or clears them when `chapters` is nil.
    public func setChapters(_ chapters: [Chapter]?, for id: LibraryEntry.ID) async throws {
        try await mutateTranscript(for: id, reindex: false) { transcript in
            transcript.chapters = chapters
            if let chapters { transcript.summary?.chapters = chapters }
        }
    }

    /// Replaces the action items found on their own, or clears them when `items` is nil.
    public func setActionItems(_ items: [ActionItem]?, for id: LibraryEntry.ID) async throws {
        try await mutateTranscript(for: id, reindex: false) { transcript in
            transcript.actionItems = items
            transcript.clearStaleAfterTrim(.actionItems)
        }
    }

    /// Replaces the entry's summary, or clears it when `summary` is nil, and re-indexes: summary text is searchable.
    /// `chapters`, when given, replaces the entry's chapter list in the same write, so the two never disagree on disk.
    public func setSummary(_ summary: Summary?, chapters: [Chapter]? = nil, for id: LibraryEntry.ID) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        var transcript = try await storedTranscript(id: id, at: bundleURL)
        let keptChapters = chapters ?? transcript.chapters
        guard transcript.summary != summary || transcript.chapters != keptChapters else {
            // The debounced transcript save can land this summary first, with indexing off.
            await indexEntry(try recacheEntry(at: bundleURL), transcript: transcript)
            return
        }
        transcript.summary = summary
        transcript.chapters = keptChapters
        transcript.clearStaleAfterTrim(.summary)
        try await updateTranscript(transcript, for: id, reindex: true)
    }

    /// Writes the on-device title and summary shown on the entry's card and makes both searchable.
    /// Returns the entry as it now stands, so a caller can update its row without listing the library.
    @discardableResult
    public func setCardMetadata(aiTitle: String?, shortSummary: String?, for id: LibraryEntry.ID) async throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        var before: (aiTitle: String?, shortSummary: String?) = (nil, nil)
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            before = (manifest.aiTitle, manifest.shortSummary)
            manifest.aiTitle = aiTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            manifest.shortSummary = shortSummary?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        }
        let entry = try recacheEntry(at: bundleURL)
        let old = Self.searchAuxiliaryText(notes: [:], transcript: nil, aiTitle: before.aiTitle, shortSummary: before.shortSummary)
        let new = Self.searchAuxiliaryText(notes: [:], transcript: nil, aiTitle: entry.aiTitle, shortSummary: entry.shortSummary)
        guard old != new, keepsSearchIndexCurrent else { return entry }
        if await !readySearchIndex().replaceAuxiliaryText(old, with: new, for: id),
           let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
        return entry
    }

    /// Appends a delivery receipt to the entry. Receipts are not searchable, so this write skips
    /// the index.
    public func appendDelivery(_ receipt: DeliveryReceipt, for id: LibraryEntry.ID) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.deliveries.append(receipt)
        }
        try recacheEntry(at: bundleURL)
    }

    /// Replaces the entry's speaker-to-person map. The names themselves live in the transcript, so
    /// this write skips the index.
    public func setSpeakerAssignments(_ assignments: [String: UUID], for id: LibraryEntry.ID) throws {
        try mutateSpeakerAssignments(for: id) { $0 = assignments }
    }

    /// Changes the entry's speaker-to-person map in place and returns what it holds afterwards.
    /// The transform runs inside the actor, so two assignments in flight can't drop each other's key.
    @discardableResult
    public func mutateSpeakerAssignments(
        for id: LibraryEntry.ID,
        _ transform: @Sendable (inout [String: UUID]) -> Void
    ) throws -> [String: UUID] {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        var updated: [String: UUID] = [:]
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            transform(&manifest.speakerAssignments)
            updated = manifest.speakerAssignments
        }
        try recacheEntry(at: bundleURL)
        return updated
    }

    /// Changes the entry's name suggestions in place and returns what it keeps afterwards; nothing of them is searchable.
    @discardableResult
    public func mutateSpeakerNameSuggestions(
        for id: LibraryEntry.ID,
        _ transform: @Sendable (inout SpeakerNameSuggestions) -> Void
    ) throws -> SpeakerNameSuggestions {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        var updated = SpeakerNameSuggestions()
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            var suggestions = manifest.speakerNameSuggestions ?? SpeakerNameSuggestions()
            transform(&suggestions)
            manifest.speakerNameSuggestions = suggestions.isEmpty ? nil : suggestions
            updated = suggestions
        }
        try recacheEntry(at: bundleURL)
        return updated
    }

    /// Sets a note for a segment within an entry, then re-indexes so notes are searchable.
    /// Pass `nil` or empty to clear it.
    public func setSegmentNote(_ note: String?, segmentID: Int, for id: LibraryEntry.ID) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            let key = String(segmentID)
            let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                manifest.segmentNotes[key] = trimmed
            } else {
                manifest.segmentNotes.removeValue(forKey: key)
            }
        }
        let entry = try recacheEntry(at: bundleURL)
        if let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
    }

    /// Replaces the lines written about the recording, then re-indexes so their words are searchable, unless `reindex` is off for a line still being typed. An empty list takes the field away.
    /// With `seen`, the ids the caller has had in its list, a stored line outside it stays: someone else wrote it since the caller read the entry.
    @discardableResult
    public func setTakeNotes(
        _ notes: [TakeNote], for id: LibraryEntry.ID, reindex: Bool = true, seen: Set<TakeNote.ID>? = nil
    ) async throws -> LibraryEntry {
        try await changeTakeNotes(for: id, reindex: reindex) { stored in
            stored = notes + (seen.map { seen in stored.filter { !seen.contains($0.id) } } ?? [])
        }
    }

    /// Writes `changed` into the lines written about the recording: a line gives its words to the one with its id or joins the list, a blank one takes its line away, and every other line stays as the entry has it.
    /// `reindex` is off for a line still being typed, as for `setTakeNotes`.
    @discardableResult
    public func mergeTakeNotes(_ changed: [TakeNote], for id: LibraryEntry.ID, reindex: Bool = true) async throws -> LibraryEntry {
        try await changeTakeNotes(for: id, reindex: reindex) { notes in
            for line in changed {
                if let index = notes.firstIndex(where: { $0.id == line.id }) {
                    notes[index].text = line.text
                } else {
                    notes.append(line)
                }
            }
        }
    }

    private func changeTakeNotes(
        for id: LibraryEntry.ID, reindex: Bool, _ change: (inout [TakeNote]) -> Void
    ) async throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            var notes = manifest.takeNotes ?? []
            change(&notes)
            let kept = notes.tidied()
            manifest.takeNotes = kept.isEmpty ? nil : kept
        }
        let entry = try recacheEntry(at: bundleURL)
        if reindex, let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
        return entry
    }

    public func setSegmentFavorite(_ isFavorite: Bool, segmentID: Int, for id: LibraryEntry.ID) throws {
        try updateFavorites(for: id) { favorites in
            if isFavorite { favorites.insert(segmentID) } else { favorites.remove(segmentID) }
        }
    }

    public func setFavoriteSegments(_ ids: Set<Int>, for id: LibraryEntry.ID) throws {
        try updateFavorites(for: id) { $0 = ids }
    }

    /// Replaces the entry's flags. An empty list is kept as one, so take markers never come back as flags.
    @discardableResult
    public func setFlags(_ flags: [EntryFlag], for id: LibraryEntry.ID) throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.flags = flags.sortedByTime()
        }
        return try recacheEntry(at: bundleURL)
    }

    /// The favorites become the segments the entry's take markers pick, or none when it has no markers:
    /// what a new transcript does to favorites that named the old segments.
    @discardableResult
    public func replaceFavoritesWithTakeMarkers(in segments: [TranscriptSegment], for id: LibraryEntry.ID) throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.favoriteSegments = TakeMarkers.favoriteSegmentIDs(markers: manifest.takeMarkers ?? [], segments: segments)
        }
        return try recacheEntry(at: bundleURL)
    }

    private func updateFavorites(for id: LibraryEntry.ID, _ mutate: (inout Set<Int>) -> Void) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            var favorites = Set(manifest.favoriteSegments)
            mutate(&favorites)
            manifest.favoriteSegments = favorites.sorted()
        }
        try recacheEntry(at: bundleURL)
    }

    /// A manifest edit leaves transcript.json alone, so an open document is still current; fall back
    /// to disk — off the actor, word timings and all — only when it isn't cached.
    func transcriptForReindex(_ id: LibraryEntry.ID, at bundleURL: URL) async -> Transcript? {
        if let cached = cachedLoaded.value(for: id) { return cached.document.transcript }
        return await offActorIO { try? ParolaDocument.read(at: bundleURL).transcript }
    }

    /// Replaces the labels on a library entry. Empty array clears them.
    public func setLabels(_ labels: [String], for id: LibraryEntry.ID) throws {
        try setLabels([id: labels])
    }

    /// Replaces the labels of each entry named, with one announce for the call. An entry that can't be written doesn't
    /// stop the others; the first failure is thrown once they are done.
    public func setLabels(_ labels: [LibraryEntry.ID: [String]]) throws {
        var failure: (any Error)?
        for (id, names) in labels {
            do {
                let bundleURL = try bundle(id)
                guard FileManager.default.fileExists(atPath: bundleURL.path) else { throw LibraryError.notFound(id) }
                try ParolaDocument.updateManifest(at: bundleURL) { $0.labels = LibraryLabel.distinct(names) }
                try recacheEntry(at: bundleURL, announcing: false)
            } catch {
                failure = failure ?? error
            }
        }
        announceManifestEdit()
        if let failure { throw failure }
    }

    /// Moves `file` into the entry in place of its audio, under the audio's own name; the rest of the entry stays as it was.
    public func replaceAudio(of id: LibraryEntry.ID, with file: URL) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        let manifest = try makeEntry(bundleURL: bundleURL).manifest
        guard let current = ParolaDocument.audioURL(in: bundleURL, manifest: manifest) else {
            throw ParolaError.ioError(FixedFailureText.noAudioToReplace)
        }
        cachedLoaded.remove(id)
        try Self.dropFullTranscription(at: bundleURL)
        let duration = try await offActorThrowingIO {
            Self.removeLeftoverReplacements(in: bundleURL)
            let staged = bundleURL.appendingPathComponent("\(Self.replacingPrefix)\(UUID().uuidString).\(current.pathExtension)")
            defer { try? FileManager.default.removeItem(at: staged) }
            try DiskFlush.flush(file)
            try FileManager.default.moveItem(at: file, to: staged)
            _ = try FileManager.default.replaceItemAt(current, withItemAt: staged)
            return FileAudioSource(url: current).synchronousDuration()
        }
        if let duration, duration > 0 {
            try ParolaDocument.updateManifest(at: bundleURL) { $0.durationSeconds = duration }
        }
        try recacheEntry(at: bundleURL)
    }

    /// Why `deleteAudio` left an entry's audio where it was.
    public enum AudioDeletionRefusal: Error, Equatable, Sendable {
        case inRecentlyDeleted
        case noAudio
        /// No transcribed words: the audio is all the entry holds.
        case noWords
        case transcriptUnreadable
    }

    /// Deletes the entry's media for good and keeps its transcript. The manifest records the day before any file goes, so an
    /// entry cut short between the two opens without audio either way, and its next load clears what was left.
    /// Audio that goes by age gives the manifest it was `judged` by, and stays, with ``AudioStays``, when the disk says otherwise by now.
    @discardableResult
    public func deleteAudio(
        of id: LibraryEntry.ID, at now: Date = Date(), judged: ParolaDocument.Manifest? = nil
    ) async throws -> LibraryEntry {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        await beginMutation(of: id)
        defer { endMutation(of: id) }
        let manifest = try makeEntry(bundleURL: bundleURL).manifest
        guard manifest.deletedAt == nil else { throw AudioDeletionRefusal.inRecentlyDeleted }
        if let judged { try checkGoesByAge(id, manifest: manifest, judged: judged) }
        guard let audio = ParolaDocument.audioURL(in: bundleURL, manifest: manifest) else { throw AudioDeletionRefusal.noAudio }
        let text = await offActorIO { try? ParolaDocument.readTranscriptText(at: bundleURL) }
        guard let text else { throw AudioDeletionRefusal.transcriptUnreadable }
        guard !text.isEmpty else { throw AudioDeletionRefusal.noWords }
        var measured: Double?
        if manifest.durationSeconds == nil {
            measured = await AsyncTimeout.run(FileReadDeadline.header) { await FileAudioSource(url: audio).estimatedDuration() } ?? nil
        }
        cachedLoaded.remove(id)
        var written = manifest
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            // Again on what this write starts from: reading the transcript took a moment, and a Keep or a pin may have landed in it.
            if let judged { try checkGoesByAge(id, manifest: manifest, judged: judged) }
            manifest.audioDeletedAt = now
            manifest.audioFilename = nil
            if let measured, measured.isFinite, measured > 0 { manifest.durationSeconds = measured }
            written = manifest
        }
        await offActorIO { Self.removeMedia(in: bundleURL) }
        didRemoveMedia?(bundleURL)
        // The files are gone by now, so a failed re-read still answers with what was written.
        return (try? recacheEntry(at: bundleURL)) ?? LibraryEntry(id: id, bundleURL: bundleURL, manifest: written)
    }

    /// Everything in a bundle made from its media: the media, a copy to play, a staged replacement and the loudness drawing.
    nonisolated static func removeMedia(in bundleURL: URL) {
        let kept: Set<String> = ["manifest.json", "transcript.json"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path)) ?? []
        for name in names where !kept.contains(name) && isMediaFileName(name) {
            try? FileManager.default.removeItem(at: bundleURL.appendingPathComponent(name))
        }
    }

    /// The bytes `deleteAudio` would free in a bundle: the files `removeMedia` takes, a symbolic link counted as itself.
    public nonisolated static func mediaBytes(in bundleURL: URL) -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path)) ?? []
        return names.filter(isMediaFileName).reduce(0) { total, name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: bundleURL.appendingPathComponent(name).path)
            return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    #if os(macOS)
    /// Whether any process, this one included, has one of the bundle's media files open: an export, a run, a copy or another app playing it. A file that can't be checked counts as open.
    public nonisolated static func mediaIsOpen(in bundleURL: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path) else { return true }
        return OpenFiles.isAnyOpen(of: names.filter(isMediaFileName).map { bundleURL.appendingPathComponent($0).path })
    }
    #endif

    nonisolated static func isMediaFileName(_ name: String) -> Bool {
        if name.hasPrefix("audio.") || name.hasPrefix(replacingPrefix) || name == LoudnessSidecar.fileName { return true }
        #if os(macOS)
        if PlaybackCopy.isBundleCopyName(name) { return true }
        #endif
        return false
    }

    static let replacingPrefix = ".replacing-"

    /// A replace that a crash cut short leaves its staged copy in the entry; the next replace clears it.
    private nonisolated static func removeLeftoverReplacements(in bundleURL: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path)) ?? []
        for name in names where name.hasPrefix(replacingPrefix) {
            try? FileManager.default.removeItem(at: bundleURL.appendingPathComponent(name))
        }
    }

    /// Records the length the entry's media actually measures, for a transcript that stored a wrong one.
    public func setDurationSeconds(_ seconds: Double, for id: LibraryEntry.ID) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.durationSeconds = seconds
        }
        try recacheEntry(at: bundleURL)
    }

    /// Stamps the entry's `lastOpenedAt` so the library can show when it was last viewed.
    public func markOpened(id: LibraryEntry.ID, at now: Date = Date()) throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.lastOpenedAt = now
        }
        // Nothing a reader shows depends on when an entry was opened, and opens are frequent.
        try recacheEntry(at: bundleURL, announcing: false)
    }

    /// Re-reads the one manifest a mutation touched and folds it into the caches, so a single-entry
    /// edit doesn't force the next read to re-decode every bundle in the library.
    @discardableResult
    func recacheEntry(at bundleURL: URL, announcing: Bool = true) throws -> LibraryEntry {
        do {
            let entry = try makeEntry(bundleURL: bundleURL)
            patchCaches(with: entry)
            if announcing { announceManifestEdit() }
            return entry
        } catch {
            ParolaLog.error(.library, "entry recache failed, caches dropped", [.error: .error(error)])
            invalidateListCaches()
            cachedLoaded.removeAll()
            throw error
        }
    }

    /// A manifest edit moves no date a reader checks, so the owner moves the folder's and keeps the new one as its own.
    private func announceManifestEdit() {
        guard role == .owner else { return }
        let before = Self.folderStamp(of: libraryURL)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: libraryURL.path)
        adoptFolderStamp(ifUnchangedFrom: before)
    }

    /// `aheadOfTies` for an entry just added: made this second, it is still the newest of them.
    private func patchCaches(with entry: LibraryEntry, aheadOfTies: Bool = false) {
        cachedActive = patched(cachedActive, with: entry, belongs: entry.deletedAt == nil) {
            aheadOfTies ? $0.createdAt >= $1.createdAt : $0.createdAt > $1.createdAt
        }
        cachedDeleted = patched(cachedDeleted, with: entry, belongs: entry.deletedAt != nil) {
            ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
        }
        cachedLoaded.patch(entry)
        // A patch is a write like any other: an in-flight primeCaches must re-scan rather than cache
        // the snapshot it took before this manifest landed.
        listCacheEpoch &+= 1
        bundleGenerations[entry.id, default: 0] &+= 1
    }

    private func patched(
        _ cache: [LibraryEntry]?,
        with entry: LibraryEntry,
        belongs: Bool,
        orderedBefore: (LibraryEntry, LibraryEntry) -> Bool
    ) -> [LibraryEntry]? {
        guard var list = cache else { return nil }
        list.removeAll { $0.id == entry.id }
        guard belongs else { return list }
        let index = list.firstIndex { orderedBefore(entry, $0) } ?? list.count
        list.insert(entry, at: index)
        return list
    }

    func removeFromCaches(id: LibraryEntry.ID) {
        cachedActive?.removeAll { $0.id == id }
        cachedDeleted?.removeAll { $0.id == id }
        cachedLoaded.remove(id)
        listCacheEpoch &+= 1
        bundleGenerations[id, default: 0] &+= 1
    }

    /// Soft-deletes by stamping `deletedAt`. The bundle stays on disk so it can be restored,
    /// but the entry leaves search and Spotlight immediately.
    public func delete(_ id: LibraryEntry.ID, at now: Date = Date()) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.deletedAt = now
        }
        try recacheEntry(at: bundleURL)
        await deindexEntry(id: id)
    }

    /// Reverses a soft-delete by clearing `deletedAt` and re-indexing the entry.
    public func restore(_ id: LibraryEntry.ID) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        try ParolaDocument.updateManifest(at: bundleURL) { manifest in
            manifest.deletedAt = nil
            manifest.replacedBy = nil
        }
        if let entry = try? recacheEntry(at: bundleURL),
           let transcript = await transcriptForReindex(id, at: bundleURL) {
            await indexEntry(entry, transcript: transcript)
        }
    }

    /// Permanently removes a bundle from disk; with `onlyIfDeleted`, only one that is in Recently Deleted.
    public func purge(_ id: LibraryEntry.ID, onlyIfDeleted: Bool = false) async throws {
        let bundleURL = try bundle(id)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw LibraryError.notFound(id)
        }
        if onlyIfDeleted, try makeEntry(bundleURL: bundleURL).deletedAt == nil { throw LibraryError.notInTrash(id) }
        let stampBefore = Self.folderStamp(of: libraryURL)
        try FileManager.default.removeItem(at: bundleURL)
        bundleNames?.remove(bundleURL.lastPathComponent)
        removeFromCaches(id: id)
        adoptFolderStamp(ifUnchangedFrom: stampBefore)
        await deindexEntry(id: id)
    }

    public struct VerificationReport: Sendable, Equatable {
        public enum Issue: Sendable, Equatable {
            case missingManifest
            case unreadableManifest
            case missingTranscript
            case versionTooNew(Int)
        }

        public struct Problem: Sendable, Equatable {
            public let bundleURL: URL
            public let issue: Issue

            public init(bundleURL: URL, issue: Issue) {
                self.bundleURL = bundleURL
                self.issue = issue
            }
        }

        public let healthy: [LibraryEntry]
        public let problems: [Problem]

        public init(healthy: [LibraryEntry], problems: [Problem]) {
            self.healthy = healthy
            self.problems = problems
        }
    }

    /// Walks every `.parola` bundle in the library and reports half-written or invalid ones.
    public func verify() async -> VerificationReport {
        let url = libraryURL
        let stampsDigests = role == .owner
        let report = await offActorIO { Self.verifySync(at: url, stampingDigests: stampsDigests) }
        // The walk stamps missing digests as it goes, so every cached manifest may now be stale.
        if stampsDigests { invalidateListCaches() }
        return report
    }

    nonisolated static func verifySync(at libraryURL: URL, stampingDigests: Bool = true) -> VerificationReport {
        let fm = FileManager.default
        guard let contents = try? contents(of: libraryURL) else {
            return VerificationReport(healthy: [], problems: [])
        }
        var healthy: [LibraryEntry] = []
        var problems: [VerificationReport.Problem] = []
        for bundleURL in contents where bundleURL.pathExtension == "parola" {
            let manifestURL = bundleURL.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else {
                problems.append(.init(bundleURL: bundleURL, issue: .missingManifest))
                continue
            }
            guard let data = try? Data(contentsOf: manifestURL) else {
                problems.append(.init(bundleURL: bundleURL, issue: .unreadableManifest))
                continue
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let manifest = try? decoder.decode(ParolaDocument.Manifest.self, from: data) else {
                problems.append(.init(bundleURL: bundleURL, issue: .unreadableManifest))
                continue
            }
            if manifest.version > ParolaDocument.Manifest.currentVersion {
                problems.append(.init(bundleURL: bundleURL, issue: .versionTooNew(manifest.version)))
                continue
            }
            let transcriptURL = bundleURL.appendingPathComponent("transcript.json")
            guard fm.fileExists(atPath: transcriptURL.path) else {
                problems.append(.init(bundleURL: bundleURL, issue: .missingTranscript))
                continue
            }
            healthy.append(
                LibraryEntry(
                    id: entryID(for: bundleURL),
                    bundleURL: bundleURL,
                    manifest: stampingDigests ? stampingDigest(manifest, at: bundleURL) : manifest
                )
            )
        }
        return VerificationReport(healthy: healthy, problems: problems)
    }

    /// The owner's verify already walks every bundle, so it is where a pre-digest bundle picks one up.
    private nonisolated static func stampingDigest(
        _ manifest: ParolaDocument.Manifest,
        at bundleURL: URL
    ) -> ParolaDocument.Manifest {
        guard manifest.sourceDigest == nil,
              let audio = ParolaDocument.audioURL(in: bundleURL, manifest: manifest),
              let digest = (try? SourceDigest.compute(contentsOf: audio)) ?? nil
        else { return manifest }
        try? ParolaDocument.updateManifest(at: bundleURL) { $0.sourceDigest = digest }
        var stamped = manifest
        stamped.sourceDigest = digest
        return stamped
    }

    /// What one Recently-Deleted purge removed, and how many bundles it left on disk.
    public struct PurgeResult: Sendable, Equatable {
        public let purgedIDs: [LibraryEntry.ID]
        public let failed: Int

        public var purged: Int { purgedIDs.count }
    }

    /// Hard-deletes any soft-deleted entry whose `deletedAt` is older than `days` before `now`.
    @discardableResult
    public func purgeDeletedOlderThan(days: Int, now: Date) async -> PurgeResult {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        if cachedDeleted == nil { await primeCaches() }
        let toPurge = (cachedDeleted ?? []).filter { ($0.deletedAt ?? .distantFuture) < cutoff }
        let stampBefore = Self.folderStamp(of: libraryURL)
        var purgedIDs: [LibraryEntry.ID] = []
        var failed = 0
        var firstFailure: (any Error)?
        for entry in toPurge {
            do {
                // The wait for the index below lets a restore in, so what is stored decides, not the list made before it.
                guard let deletedAt = try makeEntry(bundleURL: entry.bundleURL).deletedAt, deletedAt < cutoff else { continue }
                try FileManager.default.removeItem(at: entry.bundleURL)
                bundleNames?.remove(entry.bundleURL.lastPathComponent)
                removeFromCaches(id: entry.id)
                await deindexEntry(id: entry.id)
                purgedIDs.append(entry.id)
            } catch {
                failed += 1
                if firstFailure == nil { firstFailure = error }
                continue
            }
        }
        if let firstFailure {
            ParolaLog.error(
                .library, "deleted entries could not be purged",
                [.count: .int(failed), .error: .error(firstFailure)]
            )
            // A delete that failed partway can leave a bundle the cached entry no longer describes.
            invalidateListCaches()
        }
        adoptFolderStamp(ifUnchangedFrom: stampBefore)
        return PurgeResult(purgedIDs: purgedIDs, failed: failed)
    }

    func invalidateListCaches() {
        cachedActive = nil
        cachedDeleted = nil
        listCacheEpoch &+= 1
        storeGeneration &+= 1
    }

    /// Drops every in-memory cache so the next read re-scans disk, and has the next search catch the
    /// index up with the bundles. The app's `--test-mode` reset wipes the library directory directly,
    /// behind this actor's back; without this the stale list cache would resurrect entries whose bundles are already gone.
    public func dropCaches() {
        cachedActive = nil
        cachedDeleted = nil
        folderStamp = nil
        bundleNames = nil
        bundleNamesStamp = nil
        cachedLoaded.removeAll()
        listCacheEpoch &+= 1
        storeGeneration &+= 1
        searchIndexNeedsCheck = true
    }

    nonisolated func makeEntry(bundleURL: URL) throws -> LibraryEntry {
        try makeEntry(bundleURL: bundleURL, decoder: Self.manifestDecoder())
    }

    private nonisolated func makeEntry(bundleURL: URL, decoder: JSONDecoder) throws -> LibraryEntry {
        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try decoder.decode(ParolaDocument.Manifest.self, from: data)
        guard manifest.version <= ParolaDocument.Manifest.currentVersion else {
            throw ParolaError.ioError(FixedFailureText.documentTooNew(version: manifest.version))
        }
        return LibraryEntry(id: Self.entryID(for: bundleURL), bundleURL: bundleURL, manifest: manifest)
    }

    /// Copied into native storage: an id left bridged from NSURL is Unicode-normalised on every list-diff hash.
    private nonisolated static func entryID(for bundleURL: URL) -> LibraryEntry.ID {
        var id = bundleURL.deletingPathExtension().lastPathComponent
        id.makeContiguousUTF8()
        return id
    }

    /// One per scan, never a shared static: `makeEntry` is nonisolated and runs both on the actor and on the off-actor scan.
    private nonisolated static func manifestDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func uniqueEntryName(at date: Date) -> String {
        // Full UUID (122 bits), not a truncated prefix — a collision would overwrite an existing bundle.
        let prefix = isoBasic(date)
        let short = UUID().uuidString.lowercased()
        return "\(prefix)-\(short)"
    }

    private nonisolated func isoBasic(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.string(from: date)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
