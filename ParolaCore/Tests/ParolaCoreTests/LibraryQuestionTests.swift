import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Library questions")
struct LibraryQuestionTests {
    private struct FakeSource: LibraryQuestionSource {
        let documents: [LibraryQuestionDocument]
        var scoped: [String]?

        func entryIDs(in scope: LibraryQuestionScope) async -> [String]? { scoped }

        func search(_ query: String, among allowed: Set<String>?) async -> [String] {
            let terms = query.split(separator: " ").map(String.init)
            return documents
                .filter { document in
                    allowed.map { $0.contains(document.id) } ?? true
                        && terms.allSatisfy { term in
                            LibraryPassages.score(document.title, terms: [term]) > 0
                                || document.segments.contains { LibraryPassages.score(($0.speaker ?? "") + " " + $0.text, terms: [term]) > 0 }
                        }
                }
                .map(\.id)
        }

        func document(_ id: String) async -> LibraryQuestionDocument? { documents.first { $0.id == id } }
    }

    private actor InstructionLog {
        var all: [String] = []
        func add(_ text: String) { all.append(text) }
    }

    private static func document(_ id: String, _ lines: [String]) -> LibraryQuestionDocument {
        LibraryQuestionDocument(
            id: id, title: "Meeting \(id)", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            segments: lines.enumerated().map { TranscriptSegment(id: $0 + 10, start: Double($0) * 30, end: Double($0) * 30 + 29, text: $1) }
        )
    }

    private let budget = TokenBudget(contextTokens: 800, answerTokens: 200, counting: .bytes(perToken: 4))

    @Test("passages take the hit line with the lines around it and stay inside the room")
    func packsWithinTheRoom() {
        let filler = String(repeating: "filler words here ", count: 6)
        let documents = (0..<6).map { index in
            Self.document("e\(index)", [filler, "the budget for spring is set", filler, filler, "budget again", filler])
        }
        let passages = LibraryPassages.pack(documents: documents, terms: ["budget"], room: 300, budget: budget, limit: 40)

        #expect(!passages.isEmpty)
        let used = passages.reduce(0) { $0 + budget.estimate($1.text) + budget.estimate($1.title) + 16 }
        #expect(used <= 300)
        #expect(passages.map(\.number) == Array(1...passages.count))
        let first = passages.first
        #expect(first?.segmentID == 10)
        #expect(first?.text.contains("the budget for spring") == true)
    }

    @Test("two answers another model wrote to the same question are both remembered")
    func keepsEachAnswerWrittenElsewhere() async {
        let session = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: []), budget: budget, makeModel: { _ in MockLanguageModel(scriptedResponses: []) }
        )
        for text in ["One thing.", "Another."] {
            await session.keep(LibraryAnswer(question: "What does this mean?", text: text, passages: []))
        }
        #expect(await session.answers.map(\.text) == ["One thing.", "Another."])
    }

    @Test("an answer's [n] map back to the passage's recording and the time its first line starts")
    func citationsMapBack() async throws {
        let documents = [
            Self.document("a", ["hello", "we moved the launch to March", "ok"]),
            Self.document("b", ["the launch party is on Friday"]),
        ]
        let model = MockLanguageModel(scriptedResponses: ["The launch moved to March [1], with a party on Friday [2][9]. Again [1, 2]."])
        let session = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: documents), budget: budget, makeModel: { _ in model }
        )

        let answer = try await session.ask("When is the launch?")

        #expect(answer.citations.map(\.number) == [1, 2])
        #expect(answer.citations.map(\.entryID) == ["a", "b"])
        #expect(answer.citations[0].segmentID == 10)
        #expect(answer.citations[0].start == 0)
        #expect(answer.citations[1].start == 0)
        let retranscribed = [TranscriptSegment(id: 8, start: 0, end: 9, text: "x"), TranscriptSegment(id: 10, start: 40, end: 50, text: "y")]
        #expect(answer.citations[0].line(in: retranscribed)?.id == 8)
        #expect(answer.citations[0].line(in: documents[0].segments)?.id == 10)
        #expect(LibraryPassages.citedNumbers(in: "x [3] y [1; 4] z [a] [12]") == [3, 1, 4, 12])
    }

    @Test("a follow-up keeps the conversation, without the old numbers, and searches again")
    func followUpsReplayAndRetrieve() async throws {
        let documents = [Self.document("a", ["the budget is ten thousand"]), Self.document("b", ["the venue is in Milan"])]
        let model = MockLanguageModel(scriptedResponses: ["Ten thousand [1].", "Milan [1]."])
        let log = InstructionLog()
        let session = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: documents), budget: budget,
            makeModel: { instructions in
                await log.add(instructions)
                return model
            }
        )

        _ = try await session.ask("What is the budget?")
        let second = try await session.ask("And the venue?")

        let sent = try #require(await model.receivedHistories.last)
        #expect(sent.map(\.text) == ["What is the budget?", "Ten thousand.", "And the venue?"])
        #expect(second.citations.first?.entryID == "b")
        #expect(await log.all.last?.contains("Milan") == true)
        #expect(await log.all.last?.contains("ten thousand") == false)
    }

    /// Three days of a made-up library, the newest first.
    private static let days = [
        LibraryQuestionDocument(
            id: "tue", title: "Nota vocale", createdAt: Date(timeIntervalSince1970: 1_800_086_400), language: "it",
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Le chiavi del garage le ho lasciate da Franco.")]
        ),
        LibraryQuestionDocument(
            id: "mon", title: "Heron weekly", createdAt: Date(timeIntervalSince1970: 1_800_000_000), language: "en",
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "The launch moves to the ninth of February.", speaker: "Priya"),
                TranscriptSegment(id: 1, start: 5, end: 9, text: "I'll send the press list.", speaker: "Tom"),
            ]
        ),
        LibraryQuestionDocument(
            id: "old", title: "Lecture", createdAt: Date(timeIntervalSince1970: 1_790_000_000), language: "en",
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Yesterday you asked me about the exam, and last week too.")]
        ),
    ]

    private func session(_ log: InstructionLog, answer: String = "Yes.", translate: @escaping LibraryQuestionSession.Translate = { _, _, _ in nil }) -> LibraryQuestionSession {
        LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: Self.days, scoped: Self.days.map(\.id)), budget: budget,
            now: { Date(timeIntervalSince1970: 1_800_172_800) }, translate: translate,
            makeModel: { instructions in
                await log.add(instructions)
                return MockLanguageModel(scriptedResponses: [answer])
            }
        )
    }

    @Test("a question about a time is answered from what was recorded then, not from lines that say the word")
    func periodPicksTheRecordings() async throws {
        let log = InstructionLog()
        #expect(try await session(log).ask("What did we talk about yesterday?").passages.map(\.entryID) == ["tue"])
        #expect(try await session(log).ask("What was my last meeting about?").passages.first?.entryID == "tue")
        #expect(await log.all.first?.contains("1 recording.") == true)
        let nothing = try await session(log).ask("What did I record today?")
        #expect(nothing.missedPeriod && nothing.foundNothing)
        #expect(await log.all.count == 2)
    }

    @Test("a speaker, a title, a plural, a slip of the finger and the follow-up's subject find their line", arguments: [
        ("What did Tom promise?", "mon"), ("Heron", "mon"), ("When are the exams?", "old"), ("When is the Heron lanuch?", "mon"),
    ])
    func findsTheLine(question: String, entry: String) async throws {
        #expect(try await session(InstructionLog()).ask(question).passages.first?.entryID == entry)
    }

    @Test("a question whose words are in no recording is looked for in the recordings' languages")
    func translatesTheQuestion() async throws {
        let answer = try await session(InstructionLog(), translate: { _, _, target in target == "it" ? "Dove sono le chiavi?" : nil })
            .ask("Where did I leave my keys?")
        #expect(answer.passages.map(\.entryID) == ["tue"])
    }

    @Test("what an answer states and no passage holds is named, and its own small counts are not")
    func unsaidFacts() async throws {
        let wrong = "Two things: Priya moved it to the twelfth of March, and Castell agreed."
        #expect(try await session(InstructionLog(), answer: wrong).ask("When is the Heron launch?").unsaid == ["twelfth", "March", "Castell"])
        #expect(try await session(InstructionLog(), answer: "On 9 February, says Priya.").ask("When is the Heron launch?").unsaid.isEmpty)
    }

    @Test("a question no recording in scope answers runs no model")
    func nothingFound() async throws {
        let model = MockLanguageModel(scriptedResponses: ["should not run"])
        let session = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: [Self.document("a", ["hello"])]), budget: budget, makeModel: { _ in model }
        )
        let answer = try await session.ask("What about quarterly revenue?")
        #expect(answer.foundNothing)
        #expect(await model.receivedHistories.isEmpty)
    }

    @Test("the scope keeps a folder with its subfolders, a person, a date range or the picked entries")
    func scopeFilters() {
        let parent = LibraryFolder(name: "Clients")
        let child = LibraryFolder(name: "Acme", parentID: parent.id)
        let other = LibraryFolder(name: "Home")
        let tree = LibraryFolderTree(folders: [parent, child, other])
        let anna = UUID()
        func entry(_ id: String, folder: UUID?, day: Double, person: UUID? = nil) -> LibraryEntry {
            var manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en")
            manifest.createdAt = Date(timeIntervalSince1970: day * 86_400)
            manifest.folderID = folder
            if let person { manifest.speakerAssignments = ["SPEAKER_00": person] }
            return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibraryQuestionTests/\(id).parola"), manifest: manifest)
        }
        let all = [
            entry("a", folder: parent.id, day: 1), entry("b", folder: child.id, day: 2, person: anna),
            entry("c", folder: other.id, day: 3), entry("d", folder: nil, day: 4, person: anna),
        ]

        #expect(LibraryQuestionScope.folder(parent.id).entries(in: all, folders: tree).map(\.id) == ["b", "a"])
        #expect(LibraryQuestionScope.person(anna).entries(in: all, folders: tree).map(\.id) == ["d", "b"])
        let range = DateInterval(start: Date(timeIntervalSince1970: 1.5 * 86_400), end: Date(timeIntervalSince1970: 3.5 * 86_400))
        #expect(LibraryQuestionScope.dates(range).entries(in: all, folders: tree).map(\.id) == ["c", "b"])
        #expect(LibraryQuestionScope.entries(["c", "zz", "a", "c"]).entries(in: all, folders: tree).map(\.id) == ["c", "a"])
    }

    @Test("a prompt over picked entries reads each one's opening in turn")
    func promptOverASet() async throws {
        let documents = [Self.document("a", ["alpha one", "alpha two"]), Self.document("b", ["beta one"])]
        let model = MockLanguageModel(scriptedResponses: ["- alpha [1]\n- beta [2]"])
        let log = InstructionLog()
        let session = LibraryQuestionSession(
            scope: .entries(["a", "b"]), source: FakeSource(documents: documents, scoped: ["a", "b"]), budget: budget,
            makeModel: { instructions in
                await log.add(instructions)
                return model
            }
        )

        let answer = try await session.run(Prompt(name: "Bullets", instructions: "Write bullet points."))

        #expect(answer.passages.map(\.entryID) == ["a", "b"])
        #expect(answer.citations.map(\.entryID) == ["a", "b"])
        #expect(await model.receivedHistories.last?.last?.text == "Write bullet points.")
        #expect(await log.all.last?.contains("beta one") == true)
    }

    /// Writes some words, then fails, once per scripted failure; after that it answers.
    private actor BreakingModel: LanguageModel {
        private var failures: [any Error]
        private let answer: String

        init(failures: [any Error], answer: String) {
            self.failures = failures
            self.answer = answer
        }

        func respond(history: [ChatTurn]) async throws -> String { answer }

        private func next() -> (any Error)? { failures.isEmpty ? nil : failures.removeFirst() }

        nonisolated func stream(history: [ChatTurn]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { continuation in
                Task {
                    if let failure = await self.next() {
                        continuation.yield("Half an answer [2]")
                        continuation.finish(throwing: failure)
                    } else {
                        continuation.yield(self.answer)
                        continuation.finish()
                    }
                }
            }
        }
    }

    @Test("an answer that starts over says so, and one that fails partway leaves nothing in the conversation")
    func startsOverAndFails() async throws {
        let documents = [Self.document("a", ["the budget is ten"]), Self.document("b", ["the budget is twenty"])]
        let overflow = CloudLLMError.tokenBudgetExceeded(provider: .openAI, used: 2, limit: 1)
        let model = BreakingModel(failures: [overflow, CloudLLMError.declined(provider: .openAI)], answer: "Ten [1].")
        let session = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: documents), budget: budget, makeModel: { _ in model }
        )

        await #expect(throws: CloudLLMError.self) {
            for try await _ in session.stream("What is the budget?") {}
        }
        #expect(await session.answers.isEmpty)

        let again = LibraryQuestionSession(
            scope: .all, source: FakeSource(documents: documents), budget: budget,
            makeModel: { [again = BreakingModel(failures: [overflow], answer: "Ten [1].")] _ in again }
        )
        var passages: [[LibraryPassage]] = []
        var words = ""
        var completed: LibraryAnswer?
        for try await event in again.stream("What is the budget?") {
            switch event {
            case .began(let from, _):
                passages.append(from)
                words = ""
            case .delta(let delta): words += delta
            case .completed(let answer): completed = answer
            }
        }
        #expect(passages.map(\.count) == [2, 1])
        #expect(words == "Ten [1].")
        #expect(completed?.text == "Ten [1].")
        #expect(completed?.passages == passages.last)
        #expect(await again.answers.map(\.text) == ["Ten [1]."])
    }

    @Test("a folder question reads the folders as they are when it is asked")
    func foldersAreReadPerQuestion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-ask-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LibraryStore(libraryURL: url, extraIndexer: nil)
        let clients = LibraryFolder(name: "Clients")
        let inside = LibraryFolder(name: "Acme", parentID: clients.id)
        let outside = LibraryFolder(id: inside.id, name: "Acme")
        let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "the budget is ten")], language: "en", modelName: "stub")
        let entry = try await store.add(transcript: transcript, audioSource: nil, title: "Planning", folderID: inside.id)
        let tree = OSAllocatedUnfairLock(initialState: LibraryFolderTree(folders: [clients, inside]))
        let model = MockLanguageModel(scriptedResponses: ["Ten [1].", "Ten [1]."])
        let session = LibraryQuestionSession(
            scope: .folder(clients.id), source: LibraryStoreQuestionSource(store: store) { tree.withLock { $0 } }, budget: budget,
            makeModel: { _ in model }
        )

        #expect(try await session.ask("What is the budget?").citations.map(\.entryID) == [entry.id])
        tree.withLock { $0 = LibraryFolderTree(folders: [clients, outside]) }
        #expect(try await session.ask("What is the budget?").foundNothing)
        #expect(await model.receivedHistories.count == 1)
        await store.flush()
    }

    @Test("a question in Chinese or Japanese finds its recording in the whole library", arguments: [
        ("关于春天的预算我们决定了什么？", "今天我们把春天的预算定下来了。", "他们喜欢新的办公室。"),
        ("春の予算について何を決めましたか？", "春の予算は十万円に決まりました。", "新しい事務所はとても静かです。"),
    ])
    func questionsWithoutSpaces(question: String, line: String, other: String) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-ask-script-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LibraryStore(libraryURL: url, extraIndexer: nil)
        func add(_ text: String) async throws -> LibraryEntry {
            let transcript = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: text)], language: "zh", modelName: "stub")
            return try await store.add(transcript: transcript, audioSource: nil, title: "A")
        }
        let entry = try await add(line)
        _ = try await add(other)
        let session = LibraryQuestionSession(
            scope: .all, source: LibraryStoreQuestionSource(store: store) { LibraryFolderTree(folders: []) }, budget: budget,
            makeModel: { _ in MockLanguageModel(scriptedResponses: ["[1]"]) }
        )

        let answer = try await session.ask(question)
        #expect(answer.passages.map(\.entryID) == [entry.id])
        #expect(answer.passages.first?.text == line)
        await store.flush()
    }

    @Test("English and Italian questions split at spaces and signs, apostrophes too")
    func questionsWithSpaces() {
        #expect(LibraryPassages.terms(of: "What did we decide about ACME's Q3-2026 launch budget?") == ["decide", "acme", "2026", "launch", "budget"])
        #expect(LibraryPassages.terms(of: "Cos'abbiamo deciso sull'ufficio dell'agenzia?") == ["cos", "deciso", "sull", "ufficio", "dell", "agenzia"])
        #expect(LibraryPassages.score("L'ufficio dell'agenzia è pronto", terms: ["ufficio", "agenzi", "nuovo"]) == 2)
    }

    @Test("a long recording read in parts is read from start to end, and the answer says so")
    func longRecordingIsReadThroughout() async throws {
        let long = Self.document("a", (0..<600).map { "line \($0) of a long meeting about many things" })
        let model = MockLanguageModel(scriptedResponses: ["It went on [1].", "Short [1]."])
        let session = LibraryQuestionSession(
            scope: .entries(["a"]), source: FakeSource(documents: [long], scoped: ["a"]), budget: budget, makeModel: { _ in model }
        )
        let answer = try await session.run(Prompt(name: "Bullets", instructions: "Write bullet points."))
        let numbers = answer.passages.map { ($0.segmentID - 10) / 6 }
        #expect(numbers.first == 0)
        #expect(numbers.last == 99)
        #expect(numbers.contains { (40..<60).contains($0) })
        #expect(numbers == numbers.sorted())
        #expect(answer.readPartsOf == 1)
        #expect(LibraryPassages.spread(9).sorted() == Array(0..<9))

        let short = LibraryQuestionSession(
            scope: .entries(["b"]), source: FakeSource(documents: [Self.document("b", ["one line"])], scoped: ["b"]), budget: budget,
            makeModel: { _ in model }
        )
        #expect(try await short.run(Prompt(name: "Bullets", instructions: "Write bullet points.")).readPartsOf == nil)
    }

    @Test("Catch Me Up keeps the newest lines that fit and says the start was left out")
    func catchMeUpKeepsTheNewest() {
        let segments = (0..<50).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 1, text: "line number \($0) of the call") }
        let text = CatchMeUp.lines(segments, maxTokens: 60, budget: budget)
        #expect(text.hasPrefix("(The start of the meeting is left out.)"))
        #expect(text.hasSuffix("line number 49 of the call\n"))
        #expect(!text.contains("line number 0 "))
        #expect(CatchMeUp.lines(Array(segments.prefix(2)), maxTokens: 600, budget: budget).hasPrefix("00:00"))
    }
}
