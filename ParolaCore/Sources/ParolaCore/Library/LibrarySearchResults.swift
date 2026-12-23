import Foundation

/// One place in a recording's transcript where the query's terms stand: a segment that holds any of them.
public struct LibrarySearchHit: Sendable, Equatable {
    /// A position in the blank-dropped segment list `LibraryStore.load` returns.
    public let segmentIndex: Int
    public let seconds: Double
    /// Where the first term starts inside the joined transcript, in characters.
    public let textOffset: Int
    /// The word as the transcript spells it, for Find to start on.
    public let word: String
    public let snippet: String
    /// Character ranges of the terms inside `snippet`.
    public let highlights: [LibrarySearchIndex.Highlight]

    public init(
        segmentIndex: Int,
        seconds: Double,
        textOffset: Int,
        word: String,
        snippet: String,
        highlights: [LibrarySearchIndex.Highlight]
    ) {
        self.segmentIndex = segmentIndex
        self.seconds = seconds
        self.textOffset = textOffset
        self.word = word
        self.snippet = snippet
        self.highlights = highlights
    }
}

public struct LibrarySearchEntryHits: Sendable, Equatable {
    /// Every segment that holds a term; `hits` may hold fewer.
    public let total: Int
    public let hits: [LibrarySearchHit]

    public init(total: Int, hits: [LibrarySearchHit]) {
        self.total = total
        self.hits = hits
    }
}

/// What a search can look up beyond text: the people and folders the library knows about. Labels, languages and dates come from the recordings themselves.
public struct LibrarySearchContext: Sendable {
    public static let empty = LibrarySearchContext()

    public let people: [Person]
    public let folders: LibraryFolderTree
    /// Only recordings filed in this folder or below it, whatever the query says.
    public let folder: UUID?

    public init(people: [Person] = [], folders: LibraryFolderTree = .empty, folder: UUID? = nil) {
        self.people = people
        self.folders = folders
        self.folder = folder
    }
}

/// A person, folder, label, language or scope a token can name, with how many recordings it holds.
public struct LibrarySearchSuggestion: Sendable, Equatable, Identifiable {
    /// The token that applies it; `token.value` is what goes after the colon.
    public let token: LibrarySearchQuery.Token
    public let name: String
    /// A folder's path when it sits inside another one.
    public let detail: String?
    public let recordingCount: Int
    public var id: String { token.text }

    public init(token: LibrarySearchQuery.Token, name: String, detail: String? = nil, recordingCount: Int) {
        self.token = token
        self.name = name
        self.detail = detail
        self.recordingCount = recordingCount
    }
}

/// The answer to one query, ranked and grouped for the palette and the results page.
public struct LibrarySearchResults: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public let entryID: String
        public var id: String { entryID }
        /// True when the entry holds only some of the query's words, because none holds all of them.
        public let isPartial: Bool
        /// How many of the query's words and phrases the entry holds.
        public let matchedTerms: Int
        /// The title holds every word and phrase.
        public let titleMatch: Bool
        /// Character ranges of the terms inside the entry's title.
        public let titleHighlights: [LibrarySearchIndex.Highlight]
        /// The transcript itself holds a term, as opposed to the title, summary, notes or speaker names.
        public let inTranscript: Bool
        /// Segments that hold a term: exact when `hasDetail`, else a count of term occurrences.
        public let hitCount: Int
        /// At most `hitLimit` hits, in transcript order. Empty until `hasDetail`.
        public let hits: [LibrarySearchHit]
        public let hasDetail: Bool
        public let firstHit: LibrarySearchIndex.Match.FirstHit?

        public init(
            entryID: String,
            isPartial: Bool,
            matchedTerms: Int,
            titleMatch: Bool,
            titleHighlights: [LibrarySearchIndex.Highlight],
            inTranscript: Bool,
            hitCount: Int,
            hits: [LibrarySearchHit],
            hasDetail: Bool,
            firstHit: LibrarySearchIndex.Match.FirstHit?
        ) {
            self.entryID = entryID
            self.isPartial = isPartial
            self.matchedTerms = matchedTerms
            self.titleMatch = titleMatch
            self.titleHighlights = titleHighlights
            self.inTranscript = inTranscript
            self.hitCount = hitCount
            self.hits = hits
            self.hasDetail = hasDetail
            self.firstHit = firstHit
        }
    }

    public struct Counts: Sendable, Equatable {
        public let recordings: Int
        /// Recordings whose title holds the whole query.
        public let titleMatches: Int
        /// Recordings whose transcript holds a term.
        public let transcriptRecordings: Int
        /// Segment hits across every recording; see `hitsAreExact`.
        public let transcriptHits: Int
        /// False when some recordings were left without detail and count term occurrences instead.
        public let hitsAreExact: Bool
    }

    public let query: LibrarySearchQuery
    /// Best first; when `isPartial` every entry is partial.
    public let entries: [Entry]
    public let isPartial: Bool
    public let counts: Counts
    /// People, folders and labels whose names match the free text, most relevant first.
    public let people: [LibrarySearchSuggestion]
    public let folders: [LibrarySearchSuggestion]
    public let labels: [LibrarySearchSuggestion]

    public var titleMatches: [Entry] { entries.filter(\.titleMatch) }
}

/// Names compare folded, with every query word the start of some word of the name.
enum LibrarySearchNames {
    enum Closeness: Int, Comparable {
        case exact, prefix, word

        static func < (lhs: Closeness, rhs: Closeness) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func words(of folded: String) -> [Substring] {
        folded.split { !$0.isLetter && !$0.isNumber }
    }

    /// `name` and `query` arrive folded. An empty query is a prefix of everything.
    static func closeness(of name: String, to query: String) -> Closeness? {
        if query.isEmpty { return .prefix }
        if name == query { return .exact }
        if name.hasPrefix(query) { return .prefix }
        let nameWords = words(of: name)
        let queryWords = words(of: query)
        guard !queryWords.isEmpty else { return nil }
        return queryWords.allSatisfy { word in nameWords.contains { $0.hasPrefix(word) } } ? .word : nil
    }

    /// The exact matches when there are any, else everything that matches, so `person:Anna` means Anna even when an Anna Moretti exists.
    static func resolve<Item>(_ items: [(item: Item, name: String)], query: String) -> [Item] {
        let key = fold(query)
        var exact: [Item] = []
        var near: [Item] = []
        for (item, name) in items {
            switch closeness(of: fold(name), to: key) {
            case .exact: exact.append(item)
            case .some: near.append(item)
            case nil: break
            }
        }
        return exact.isEmpty ? near : exact
    }
}

/// The recordings a query's tokens allow, resolved once against the library's people, folders and labels.
struct LibrarySearchFilter {
    private let peopleSets: [Set<UUID>]
    private let folderSets: [Set<UUID>]
    private let labelSets: [Set<String>]
    private let languages: [String]
    private let from: Date?
    private let until: Date?
    private let folders: LibraryFolderTree

    init(query: LibrarySearchQuery, context: LibrarySearchContext, entries: [LibraryEntry]) {
        folders = context.folders
        from = query.from
        until = query.until
        languages = query.values(of: .lang)
        peopleSets = query.values(of: .person).map { value in
            Set(LibrarySearchNames.resolve(context.people.map { ($0.id, $0.name) }, query: value))
        }
        folderSets = (context.folder.map { [context.folders.subtree(of: $0)] } ?? []) + query.values(of: .folder).map { value in
            var matched = LibrarySearchFilter.folders(named: value, in: context.folders)
            var subtree = Set<UUID>()
            while let id = matched.popLast() { subtree.formUnion(context.folders.subtree(of: id)) }
            return subtree
        }
        let labelValues = query.values(of: .label)
        if labelValues.isEmpty {
            labelSets = []
        } else {
            let known = Set(entries.flatMap(\.labels).map(LibrarySearchNames.fold))
            labelSets = labelValues.map { value in
                Set(LibrarySearchNames.resolve(known.map { ($0, $0) }, query: value))
            }
        }
    }

    private static func folders(named value: String, in tree: LibraryFolderTree) -> [UUID] {
        if value.contains("/"), case .found(let folder) = tree.folder(atPath: value) { return [folder.id] }
        if value.contains("/") {
            let key = LibrarySearchNames.fold(value)
            return tree.paths().filter { LibrarySearchNames.fold($0.path).hasPrefix(key) }.map(\.folder.id)
        }
        return LibrarySearchNames.resolve(tree.folders.map { ($0.id, $0.name) }, query: value)
    }

    func allows(_ entry: LibraryEntry) -> Bool {
        for people in peopleSets where !entry.speakerAssignments.values.contains(where: people.contains) { return false }
        for set in folderSets {
            guard let folder = folders.folderID(of: entry), set.contains(folder) else { return false }
        }
        for set in labelSets where !entry.labels.contains(where: { set.contains(LibrarySearchNames.fold($0)) }) { return false }
        for code in languages where !Self.language(entry.language, matches: code) { return false }
        if let from, entry.createdAt < from { return false }
        if let until, entry.createdAt >= until { return false }
        return true
    }

    private static func language(_ language: String, matches code: String) -> Bool {
        let value = language.lowercased().replacingOccurrences(of: "_", with: "-")
        return value == code || value.hasPrefix(code + "-")
    }
}

/// The people, folders and labels a library holds, for the palette's facets and for completing a token's value.
enum LibrarySearchSuggestions {
    static func people(matching text: String, entries: [LibraryEntry], context: LibrarySearchContext) -> [LibrarySearchSuggestion] {
        let key = LibrarySearchNames.fold(text)
        var counts: [UUID: Int] = [:]
        for entry in entries {
            for id in entry.personIDs { counts[id, default: 0] += 1 }
        }
        return rank(context.people.compactMap { person in
            guard let count = counts[person.id], let closeness = LibrarySearchNames.closeness(of: LibrarySearchNames.fold(person.name), to: key) else { return nil }
            let suggestion = LibrarySearchSuggestion(token: .init(kind: .person, value: person.name), name: person.name, recordingCount: count)
            return (suggestion, closeness)
        })
    }

    static func folders(matching text: String, entries: [LibraryEntry], context: LibrarySearchContext) -> [LibrarySearchSuggestion] {
        let key = LibrarySearchNames.fold(text)
        let counts = context.folders.counts(for: entries)
        let nameCounts = Dictionary(grouping: context.folders.folders, by: { LibrarySearchNames.fold($0.name) }).mapValues(\.count)
        return rank(context.folders.folders.compactMap { folder in
            guard let closeness = LibrarySearchNames.closeness(of: LibrarySearchNames.fold(folder.name), to: key) else { return nil }
            let path = context.folders.path(of: folder.id) ?? folder.name
            let unique = nameCounts[LibrarySearchNames.fold(folder.name)] == 1
            let parent = context.folders.ancestors(of: folder.id).map(\.name).joined(separator: "/")
            let suggestion = LibrarySearchSuggestion(
                token: .init(kind: .folder, value: unique ? folder.name : path),
                name: folder.name,
                detail: parent.isEmpty ? nil : parent,
                recordingCount: counts[folder.id] ?? 0
            )
            return (suggestion, closeness)
        })
    }

    static func labels(matching text: String, entries: [LibraryEntry]) -> [LibrarySearchSuggestion] {
        let key = LibrarySearchNames.fold(text)
        var spelled: [String: String] = [:]
        var counts: [String: Int] = [:]
        for entry in entries {
            for label in Set(entry.labels.map(LibrarySearchNames.fold)) {
                counts[label, default: 0] += 1
            }
            for label in entry.labels where spelled[LibrarySearchNames.fold(label)] == nil {
                spelled[LibrarySearchNames.fold(label)] = label
            }
        }
        return rank(counts.compactMap { folded, count in
            guard let closeness = LibrarySearchNames.closeness(of: folded, to: key), let name = spelled[folded] else { return nil }
            return (LibrarySearchSuggestion(token: .init(kind: .label, value: name), name: name, recordingCount: count), closeness)
        })
    }

    static func languages(matching text: String, entries: [LibraryEntry]) -> [LibrarySearchSuggestion] {
        let key = text.lowercased()
        var counts: [String: Int] = [:]
        for entry in entries {
            let code = entry.language.lowercased().replacingOccurrences(of: "_", with: "-")
            if code.range(of: "^[a-z]{2,3}(-[a-z0-9]{2,8})*$", options: .regularExpression) != nil { counts[code, default: 0] += 1 }
        }
        return rank(counts.compactMap { code, count in
            guard code.hasPrefix(key) else { return nil }
            return (LibrarySearchSuggestion(token: .init(kind: .lang, value: code), name: code, recordingCount: count), .prefix)
        })
    }

    static func scopes(matching text: String) -> [LibrarySearchSuggestion] {
        let key = text.lowercased()
        return [LibrarySearchQuery.Scope.transcripts, .titles].compactMap { scope in
            scope.rawValue.hasPrefix(key)
                ? LibrarySearchSuggestion(token: .init(kind: .scope, value: scope.rawValue), name: scope.rawValue, recordingCount: 0)
                : nil
        }
    }

    private static func rank(_ found: [(LibrarySearchSuggestion, LibrarySearchNames.Closeness)]) -> [LibrarySearchSuggestion] {
        found.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            if lhs.0.recordingCount != rhs.0.recordingCount { return lhs.0.recordingCount > rhs.0.recordingCount }
            return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending
        }.map(\.0)
    }
}
