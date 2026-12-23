import Foundation

/// Which recordings a library question reads.
public enum LibraryQuestionScope: Sendable, Hashable {
    case all
    /// The folder and every folder below it.
    case folder(UUID)
    /// The recordings where one of the speakers stands for this person.
    case person(UUID)
    case dates(DateInterval)
    /// These recordings, in this order.
    case entries([String])

    /// The entries the scope holds, newest first, or in the given order for `.entries`.
    public func entries(in all: [LibraryEntry], folders: LibraryFolderTree) -> [LibraryEntry] {
        switch self {
        case .all:
            return all.sorted { $0.createdAt > $1.createdAt }
        case .folder(let id):
            let subtree = folders.subtree(of: id)
            return all.filter { folders.folderID(of: $0).map(subtree.contains) ?? false }.sorted { $0.createdAt > $1.createdAt }
        case .person(let id):
            return all.filter { $0.assigns(personID: id) }.sorted { $0.createdAt > $1.createdAt }
        case .dates(let interval):
            return all.filter { interval.contains($0.createdAt) }.sorted { $0.createdAt > $1.createdAt }
        case .entries(let ids):
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            return ids.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
        }
    }
}

extension LibraryQuestionScope {
    /// The scope of the person with that name, ignoring case and accents.
    public static func person(named name: String, among people: [Person]) throws -> LibraryQuestionScope {
        guard let match = people.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            throw UnknownPerson(name: name)
        }
        return .person(match.id)
    }

    public struct UnknownPerson: LocalizedError {
        public let name: String
        public var errorDescription: String? { "No person in Parola is named \(name)." }
    }
}

/// One recording a question can read: what a passage names it by, and its lines.
public struct LibraryQuestionDocument: Sendable {
    public let id: String
    public let title: String
    public let createdAt: Date
    public let segments: [TranscriptSegment]

    public init(id: String, title: String, createdAt: Date, segments: [TranscriptSegment]) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.segments = segments
    }
}

/// Where a library question finds its recordings. The library store is one; a test hands its own.
public protocol LibraryQuestionSource: Sendable {
    /// The scope's entry ids, newest first, or nil when the scope is the whole library.
    func entryIDs(in scope: LibraryQuestionScope) async -> [String]?
    /// Entries holding the query's words, best first, limited to `allowed` when it is set.
    func search(_ query: String, among allowed: Set<String>?) async -> [String]
    func document(_ id: String) async -> LibraryQuestionDocument?
}

/// A stretch of one recording handed to the model under its number.
public struct LibraryPassage: Sendable, Hashable, Identifiable {
    public let number: Int
    public let entryID: String
    public let title: String
    public let createdAt: Date
    public let segmentID: Int
    public let start: Double
    public let text: String

    public var id: Int { number }
}

/// A [n] in an answer, mapped back to the recording and the moment it came from.
public struct LibraryCitation: Sendable, Hashable, Identifiable {
    public let number: Int
    public let entryID: String
    public let title: String
    public let createdAt: Date
    public let segmentID: Int
    public let start: Double

    public var id: Int { number }

    /// The citation of `passage` under its number.
    public init(_ passage: LibraryPassage) {
        number = passage.number
        entryID = passage.entryID
        title = passage.title
        createdAt = passage.createdAt
        segmentID = passage.segmentID
        start = passage.start
    }

    /// The line it opens. A transcript made again since has other lines under the same ids, so there the one spoken at that time.
    public func line(in segments: [TranscriptSegment]) -> TranscriptSegment? {
        if let same = segments.first(where: { $0.id == segmentID }), same.start == start { return same }
        return segments.last { $0.start <= start } ?? segments.first
    }
}

public struct LibraryAnswer: Sendable, Hashable {
    public let question: String
    public let text: String
    /// Every [n] the answer uses, in the order it first uses them.
    public let citations: [LibraryCitation]
    public let passages: [LibraryPassage]
    /// The model reached its length limit, so the text stops short.
    public let cutOff: Bool
    /// How many recordings it read parts of, when it went through the scope and couldn't take in all of it; nil otherwise.
    public let readPartsOf: Int?

    /// An answer written from `passages`, its citations read from the text.
    public init(question: String, text: String, passages: [LibraryPassage], cutOff: Bool = false, readPartsOf: Int? = nil) {
        self.question = question
        self.text = text
        self.passages = passages
        self.cutOff = cutOff
        self.readPartsOf = readPartsOf
        citations = LibraryPassages.citations(in: text, passages: passages)
    }

    /// Nothing in scope held the question's words, so no model ran.
    public var foundNothing: Bool { passages.isEmpty }

    /// An answer's text without its [n], for a place that can't open them.
    public static func withoutCitations(_ text: String) -> String { LibraryPassages.withoutCitations(text) }
}

/// An answer on its way.
public enum LibraryAnswerEvent: Sendable {
    /// The model starts writing from these passages, with ``LibraryAnswer/readPartsOf`` as the answer will have it.
    /// When it comes again, the answer starts over from fewer and the words so far are void.
    case began([LibraryPassage], readPartsOf: Int?)
    case delta(String)
    case completed(LibraryAnswer)
}

/// Which lines of the recordings in scope a question is answered from.
public enum LibraryQuestionReading: Sendable, Hashable {
    /// The lines that hold the question's words; when a scope narrower than the library has none, as `everyRecording`.
    case matches
    /// Each recording's share, newest first, whatever words the question holds.
    case everyRecording
}

/// Answers questions about many recordings at once: each question searches the library for passages,
/// packs as many as the model's window allows, and asks for an answer that cites them as [n].
/// Follow-ups keep the conversation and search again.
public actor LibraryQuestionSession {
    public private(set) var scope: LibraryQuestionScope
    private let source: any LibraryQuestionSource
    private let budget: TokenBudget
    private let makeModel: @Sendable (String) async throws -> any LanguageModel
    public private(set) var answers: [LibraryAnswer] = []
    private var lastTerms: [String] = []

    static let maxEntries = 12
    static let maxPassages = 40

    public init(
        scope: LibraryQuestionScope,
        source: any LibraryQuestionSource,
        budget: TokenBudget,
        makeModel: @escaping @Sendable (String) async throws -> any LanguageModel
    ) {
        self.scope = scope
        self.source = source
        self.budget = budget
        self.makeModel = makeModel
    }

    public func ask(_ question: String) async throws -> LibraryAnswer {
        try await answer(question, reading: .matches, heard: nil)
    }

    /// Runs a saved prompt over the scope: each recording gives its share of passages, whatever words the prompt holds.
    public func run(_ prompt: Prompt) async throws -> LibraryAnswer {
        try await answer(prompt.instructions, reading: .everyRecording, heard: nil)
    }

    /// The answer as it is written. A `scope` holds for this question and the ones after it, which keep the conversation.
    /// An answer that hit the model's length limit is kept with what arrived and marked ``LibraryAnswer/cutOff``.
    public nonisolated func stream(
        _ question: String, reading: LibraryQuestionReading = .matches, in scope: LibraryQuestionScope? = nil
    ) -> AsyncThrowingStream<LibraryAnswerEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let scope { await self.move(to: scope) }
                    let answer = try await self.answer(question, reading: reading) { continuation.yield($0) }
                    continuation.yield(.completed(answer))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Keeps the words of an answer the user stopped, unless it was finished and recorded first.
    public func keepStopped(_ answer: LibraryAnswer) {
        if let last = answers.last, last.question == answer.question, last.passages == answer.passages { return }
        answers.append(answer)
    }

    /// Keeps an answer that another model wrote, so the questions after it can follow on from it.
    public func keep(_ answer: LibraryAnswer) {
        answers.append(answer)
    }

    private func move(to scope: LibraryQuestionScope) {
        self.scope = scope
    }

    private func answer(
        _ question: String, reading: LibraryQuestionReading, heard: (@Sendable (LibraryAnswerEvent) -> Void)?
    ) async throws -> LibraryAnswer {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        var terms = reading == .matches ? LibraryPassages.terms(of: question) : []
        if terms.isEmpty, reading == .matches { terms = lastTerms }
        var found = terms.isEmpty ? await scopedDocuments() : (documents: await retrieve(terms: terms), leavesOut: false)
        lastTerms = terms
        let turns = LibraryPassages.replayedTurns(answers, room: budget.tokens / 6, budget: budget)
        let used = budget.estimate(LibraryPassages.header) + budget.estimate(question)
            + turns.reduce(0) { $0 + budget.estimate($1.text) + 4 } + 16
        func pack(limit: Int) -> [LibraryPassage] {
            LibraryPassages.pack(documents: found.documents, terms: terms, room: budget.tokens - used, budget: budget, limit: limit)
        }
        var passages = pack(limit: Self.maxPassages)
        if passages.isEmpty, !terms.isEmpty, scope != .all {
            terms = []
            found = await scopedDocuments()
            passages = pack(limit: Self.maxPassages)
        }
        let stretches = terms.isEmpty ? LibraryPassages.stretchCount(found.documents) : 0
        func partsRead() -> Int? {
            guard terms.isEmpty, found.leavesOut || passages.count < stretches else { return nil }
            return Set(passages.map(\.entryID)).count
        }
        guard !passages.isEmpty else {
            return LibraryAnswer(question: question, text: "", passages: [])
        }
        let user = ChatTurn(role: .user, text: question)
        let reply: (text: String, cutOff: Bool)
        do {
            reply = try await write(from: passages, readPartsOf: partsRead(), history: turns + [user], heard: heard)
        } catch where passages.count > 1 && LanguageModelFactory.isContextOverflow(error) {
            passages = pack(limit: passages.count / 2)
            reply = try await write(from: passages, readPartsOf: partsRead(), history: [user], heard: heard)
        }
        try Task.checkCancellation()
        let answer = LibraryAnswer(
            question: question, text: reply.text.trimmingCharacters(in: .whitespacesAndNewlines), passages: passages,
            cutOff: reply.cutOff, readPartsOf: partsRead()
        )
        if !answer.text.isEmpty { answers.append(answer) }
        return answer
    }

    private func write(
        from passages: [LibraryPassage], readPartsOf: Int?, history: [ChatTurn], heard: (@Sendable (LibraryAnswerEvent) -> Void)?
    ) async throws -> (text: String, cutOff: Bool) {
        let model = try await makeModel(LibraryPassages.instructions(for: passages))
        guard let heard else { return (try await model.respond(history: history), false) }
        heard(.began(passages, readPartsOf: readPartsOf))
        var text = ""
        do {
            for try await delta in model.stream(history: history) {
                try Task.checkCancellation()
                text += delta
                heard(.delta(delta))
            }
        } catch is ReplyCutOff where !text.allSatisfy(\.isWhitespace) {
            return (text, true)
        }
        return (text, false)
    }

    /// The scope's recordings holding the terms, best first: the whole query's matches, then each word's on its own.
    private func retrieve(terms: [String]) async -> [LibraryQuestionDocument] {
        let scoped = await source.entryIDs(in: scope)
        if let scoped, scoped.isEmpty { return [] }
        let allowed = scoped.map(Set.init)
        var lists = [await source.search(terms.joined(separator: " "), among: allowed)]
        if terms.count > 1 {
            for term in terms.prefix(6) { lists.append(await source.search(term, among: allowed)) }
        }
        var documents: [LibraryQuestionDocument] = []
        for id in LibraryPassages.merged(lists).prefix(Self.maxEntries) {
            if let document = await source.document(id) { documents.append(document) }
        }
        return documents
    }

    /// The first recordings of the scope, and whether it holds more of them than are read.
    private func scopedDocuments() async -> (documents: [LibraryQuestionDocument], leavesOut: Bool) {
        let everything = LibraryQuestionScope.dates(DateInterval(start: .distantPast, end: .distantFuture))
        guard let scoped = await source.entryIDs(in: scope == .all ? everything : scope) else { return ([], false) }
        var documents: [LibraryQuestionDocument] = []
        for id in scoped.prefix(Self.maxEntries) {
            if let document = await source.document(id) { documents.append(document) }
        }
        return (documents, scoped.count > Self.maxEntries)
    }
}

/// The pieces of a library question that need no model: words, passages, packing, citations.
enum LibraryPassages {
    static let header = """
        You answer questions about the user's recordings using only the numbered passages below. Each passage names its recording, the day it was made and the time in the recording where the passage starts. After each sentence that uses a passage, cite it as [n], or [1][3] for several. If the passages don't hold the answer, say so in one sentence. If the message is only small talk, answer kindly in a few words without the passages and ask what the user would like to know from the recordings. Never add facts the passages don't state. Answer in the language of the question, in a few sentences unless asked for more.

        PASSAGES:

        """

    static func instructions(for passages: [LibraryPassage]) -> String {
        header + passages.map(render).joined(separator: "\n")
    }

    static func render(_ passage: LibraryPassage) -> String {
        "[\(passage.number)] \(passage.title) — \(day(passage.createdAt)), \(Timecode.format(passage.start))\n\(passage.text)\n"
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }

    /// The question's own words: three letters or more, or two in a script such as Chinese, and not one of the little words every question holds.
    static func terms(of question: String) -> [String] {
        var seen = Set<String>()
        return words(in: question).filter { word in
            guard word.count > 2 || word.count == 2 && MeetingSummary.Script.used(in: word).contains(.other) else { return false }
            return !stopWords.contains(word) && seen.insert(word).inserted
        }
    }

    /// The words of `text` in lowercase. Scripts that put no spaces between them are split first the way the library's search splits them.
    private static func words(in text: String) -> [String] {
        let text = text.lowercased()
        let runsOn = text.unicodeScalars.contains { $0.value > 0x52F } && MeetingSummary.Script.used(in: text).contains(.other)
        return (runsOn ? LibrarySearchIndex.tokenize(text) : [text]).flatMap { piece in
            piece.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
    }

    /// Each list's best first, taken in turn, so a word only a few recordings hold still gets its place.
    static func merged(_ lists: [[String]]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        let longest = lists.map(\.count).max() ?? 0
        for rank in 0..<longest {
            for list in lists where rank < list.count {
                if seen.insert(list[rank]).inserted { out.append(list[rank]) }
            }
        }
        return out
    }

    /// The passages that fit `room` tokens: the lines that hold the most terms with one line either side,
    /// or with no terms, stretches spread over the whole of each recording. Numbered by recording, then by time.
    static func pack(
        documents: [LibraryQuestionDocument], terms: [String], room: Int, budget: TokenBudget, limit: Int
    ) -> [LibraryPassage] {
        let candidates = terms.isEmpty ? coverage(documents) : hits(documents, terms: terms)
        var left = room
        var picked: [Candidate] = []
        for candidate in candidates {
            guard picked.count < limit else { break }
            let cost = budget.estimate(candidate.text) + budget.estimate(candidate.title) + 16
            guard cost <= left else { continue }
            left -= cost
            picked.append(candidate)
        }
        picked.sort { ($0.rank, $0.start) < ($1.rank, $1.start) }
        return picked.enumerated().map { index, candidate in
            let document = documents[candidate.rank]
            return LibraryPassage(
                number: index + 1, entryID: document.id, title: document.title, createdAt: document.createdAt,
                segmentID: candidate.segmentID, start: candidate.start, text: candidate.text
            )
        }
    }

    struct Candidate {
        let rank: Int
        let score: Int
        let segmentID: Int
        let start: Double
        let title: String
        let text: String
    }

    private static func hits(_ documents: [LibraryQuestionDocument], terms: [String]) -> [Candidate] {
        var out: [Candidate] = []
        for (rank, document) in documents.enumerated() {
            let segments = document.segments
            let scores = segments.map { score($0.text, terms: terms) }
            var windows: [(range: ClosedRange<Int>, score: Int)] = []
            for index in segments.indices where scores[index] > 0 {
                let range = max(0, index - 1)...min(segments.count - 1, index + 1)
                if let last = windows.last, last.range.upperBound >= range.lowerBound {
                    windows[windows.count - 1] = (last.range.lowerBound...range.upperBound, max(last.score, scores[index]))
                } else {
                    windows.append((range, scores[index]))
                }
            }
            for window in windows {
                let lines = Array(segments[window.range])
                guard let first = lines.first else { continue }
                out.append(Candidate(
                    rank: rank, score: window.score, segmentID: first.id, start: first.start, title: document.title, text: text(of: lines)
                ))
            }
        }
        return out.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.start < rhs.start
        }
    }

    static let coverageLines = 6

    /// The recordings in turn, each giving its stretches in the order of `spread`, so whatever fits runs from its start to its end.
    private static func coverage(_ documents: [LibraryQuestionDocument]) -> [Candidate] {
        merged(documents.enumerated().map { rank, document in
            let stretches = stretches(of: document, rank: rank)
            return spread(stretches.count).map { stretches[$0] }
        })
    }

    static func stretchCount(_ documents: [LibraryQuestionDocument]) -> Int {
        documents.reduce(0) { $0 + stretches(of: $1, rank: 0).count }
    }

    private static func stretches(of document: LibraryQuestionDocument, rank: Int) -> [Candidate] {
        stride(from: 0, to: document.segments.count, by: coverageLines).compactMap { start in
            let lines = Array(document.segments[start..<min(document.segments.count, start + coverageLines)])
            let words = text(of: lines)
            guard !words.isEmpty else { return nil }
            return Candidate(rank: rank, score: 0, segmentID: lines[0].id, start: lines[0].start, title: document.title, text: words)
        }
    }

    /// The first, the last, then the middle of every gap left, widest gaps first: any number taken from the front is spread over all.
    static func spread(_ count: Int) -> [Int] {
        guard count > 2 else { return Array(0..<count) }
        var order = [0, count - 1]
        var gaps = [(0, count - 1)]
        var next = 0
        while next < gaps.count {
            let (low, high) = gaps[next]
            next += 1
            guard high - low > 1 else { continue }
            let middle = (low + high) / 2
            order.append(middle)
            gaps.append((low, middle))
            gaps.append((middle, high))
        }
        return order
    }

    private static func merged(_ lists: [[Candidate]]) -> [Candidate] {
        var out: [Candidate] = []
        let longest = lists.map(\.count).max() ?? 0
        for index in 0..<longest {
            for list in lists where index < list.count { out.append(list[index]) }
        }
        return out
    }

    /// How many of the terms start a word of `text`, as the library's search matches them.
    static func score(_ text: String, terms: [String]) -> Int {
        let words = words(in: text)
        return terms.count { term in words.contains { $0.hasPrefix(term) } }
    }

    private static func text(of lines: [TranscriptSegment]) -> String {
        var out: [String] = []
        var speaker: String?
        for line in lines {
            let body = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let name = line.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty, name != speaker {
                out.append("\(name): \(body)")
                speaker = name
            } else {
                out.append(body)
            }
        }
        return out.joined(separator: "\n")
    }

    /// The numbers an answer cites that name a passage, each once, in the order they first appear.
    static func citations(in text: String, passages: [LibraryPassage]) -> [LibraryCitation] {
        let byNumber = Dictionary(passages.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Int>()
        var out: [LibraryCitation] = []
        for number in citedNumbers(in: text) where seen.insert(number).inserted {
            guard let passage = byNumber[number] else { continue }
            out.append(LibraryCitation(passage))
        }
        return out
    }

    /// Every number inside square brackets, as [2] or [2, 5] write them.
    static func citedNumbers(in text: String) -> [Int] {
        text.matches(of: /\[(\d+(?:\s*[,;]\s*\d+)*)\]/).flatMap { match in
            match.output.1.split(whereSeparator: { $0 == "," || $0 == ";" }).compactMap {
                Int($0.trimmingCharacters(in: .whitespaces))
            }
        }
    }

    /// The newest questions and answers that fit `room`, starting on a question, their [n] taken out: the numbers named other passages.
    static func replayedTurns(_ answers: [LibraryAnswer], room: Int, budget: TokenBudget) -> [ChatTurn] {
        var left = room
        var kept: [[ChatTurn]] = []
        for answer in answers.reversed() {
            let reply = withoutCitations(answer.text)
            let cost = budget.estimate(answer.question) + budget.estimate(reply) + 8
            guard cost <= left else { break }
            left -= cost
            kept.append([ChatTurn(role: .user, text: answer.question), ChatTurn(role: .assistant, text: reply)])
        }
        return kept.reversed().flatMap { $0 }
    }

    static func withoutCitations(_ text: String) -> String {
        text.replacing(/\s*\[\d+(?:\s*[,;]\s*\d+)*\]/, with: "")
    }

    static let stopWords: Set<String> = [
        "the", "and", "for", "are", "was", "were", "what", "when", "where", "which", "who", "whom", "why", "how", "did",
        "does", "has", "have", "had", "about", "with", "from", "that", "this", "these", "those", "there", "their", "they",
        "them", "you", "your", "our", "can", "could", "would", "should", "will", "any", "all", "say", "said", "tell",
        "into", "than", "then", "also", "just", "some", "been", "being", "its", "not", "but", "out", "over", "between",
        "che", "chi", "cosa", "come", "quando", "dove", "perché", "quale", "quali", "della", "delle", "dello", "degli",
        "del", "nel", "nella", "nelle", "sul", "sulla", "per", "con", "una", "uno", "gli", "sono", "stato", "stata",
        "hanno", "abbiamo", "detto", "anche", "questo", "questa", "quello", "quella", "tra", "fra",
        "qué", "quién", "cómo", "cuándo", "dónde", "por", "para", "los", "las", "sobre", "que",
        "quoi", "qui", "comment", "quand", "pourquoi", "les", "des", "une", "dans", "sur", "pour", "avec", "est",
        "wer", "wie", "wann", "warum", "welche", "der", "die", "das", "den", "dem", "und", "mit", "über", "ist",
        "我们", "你们", "他们", "她们", "大家", "什么", "怎么", "怎样", "怎么样", "为什么", "哪里", "哪些", "哪个", "时候", "多少", "关于", "这个",
        "那个", "这些", "那些", "是否", "没有", "有没有", "可以", "已经", "还是", "以及", "因为", "所以", "但是", "如果", "告诉", "我們", "你們",
        "他們", "什麼", "怎麼", "為什麼", "哪裡", "時候", "關於", "這個", "那個", "這些", "沒有", "還是", "告訴",
        "です", "ます", "でし", "まし", "ませ", "いつ", "どこ", "だれ", "どう", "なに", "なぜ", "どの", "どれ", "どんな", "いくつ", "いくら", "これ",
        "それ", "あれ", "この", "その", "あの", "ここ", "そこ", "こと", "もの", "つい", "という", "する", "いる", "ある", "なる", "なり", "なっ",
        "から", "まで", "より", "など", "ください", "教え", "私たち",
    ]
}

/// Reads a library question's passages straight from the library store.
public struct LibraryStoreQuestionSource: LibraryQuestionSource {
    private let store: LibraryStore
    private let folders: @Sendable () async -> LibraryFolderTree

    /// `folders` is asked for the tree at each question, since a conversation outlives changes to the folders.
    public init(store: LibraryStore, folders: @escaping @Sendable () async -> LibraryFolderTree) {
        self.store = store
        self.folders = folders
    }

    public func entryIDs(in scope: LibraryQuestionScope) async -> [String]? {
        guard scope != .all else { return nil }
        return scope.entries(in: await store.list(), folders: await folders()).map(\.id)
    }

    public func search(_ query: String, among allowed: Set<String>?) async -> [String] {
        let ids = await store.search(query, snippetLimit: 0).map(\.entryID)
        guard let allowed else { return ids }
        return ids.filter(allowed.contains)
    }

    public func document(_ id: String) async -> LibraryQuestionDocument? {
        guard let loaded = try? await store.load(id), loaded.entry.deletedAt == nil else { return nil }
        return LibraryQuestionDocument(
            id: id, title: loaded.entry.title, createdAt: loaded.entry.createdAt, segments: loaded.document.transcript.segments
        )
    }
}

/// A few bullet points on what a meeting still running has said so far.
public enum CatchMeUp {
    static let instructions = """
        Someone in a meeting that is still going on looked away and wants to catch up. From the transcript below, write three to six short bullet points, each starting with "- ", on what has been said and decided so far, newest last. Name who said it when the lines show speakers. Use only what the transcript says. Write in the transcript's language.

        TRANSCRIPT:

        """

    /// The newest lines that fit `maxTokens`, in order; a note stands in for the lines left out.
    static func lines(_ segments: [TranscriptSegment], maxTokens: Int, budget: TokenBudget) -> String {
        var left = maxTokens
        var kept: [String] = []
        for segment in segments.reversed() {
            guard let line = TranscriptPromptContext.timestampedLine(for: segment) else { continue }
            let cost = budget.estimate(line)
            guard cost <= left else { break }
            left -= cost
            kept.append(line)
        }
        let dropped = segments.count(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) - kept.count
        return (dropped > 0 ? "(The start of the meeting is left out.)\n" : "") + kept.reversed().joined()
    }

    /// The summary as the model writes it, or nil when nothing has been said yet.
    public static func summarise(
        _ segments: [TranscriptSegment],
        budget: TokenBudget,
        makeModel: @Sendable (String) async throws -> any LanguageModel
    ) async throws -> String? {
        let room = budget.tokens - budget.estimate(instructions) - 64
        let transcript = lines(segments, maxTokens: room, budget: budget)
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let model = try await makeModel(instructions + transcript)
        let raw = try await model.respond(to: "Catch me up.")
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
