import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Meeting summary")
struct MeetingSummaryTests {
    private func transcript(_ lines: [(speaker: String, text: String)]) -> Transcript {
        Transcript(
            segments: lines.enumerated().map {
                TranscriptSegment(id: $0, start: Double($0 * 10), end: Double($0 * 10 + 9), text: $1.text, speaker: $1.speaker)
            },
            language: "en",
            modelName: "stub"
        )
    }

    private var planning: Transcript {
        transcript([
            ("Laura", "Shall we take the office near the station? I would like to settle that today if nobody minds."),
            ("Luca", "Yes, let's take it. I'll call the agency this afternoon and ask them to hold it for us until the end of the month."),
            ("Laura", "Good. Somebody should ask the movers what they charge, by the way, but that can wait a little."),
            ("Luca", "Wait, the station office won't be ready in July, they still have to redo the bathrooms there."),
            ("Laura", "Then let's take the one in Mazzini Street instead and move in July, even if it costs more."),
        ])
    }

    private func planning(ending: String) -> Transcript {
        var planning = planning
        planning.segments.append(TranscriptSegment(id: 5, start: 50, end: 59, text: ending, speaker: "Laura"))
        planning.segments.remove(at: 2)
        return planning
    }

    /// Knows the words these tests use, since what the system knows depends on the languages a Mac has.
    private static let tagger = WordTagger(
        isPerson: { $0 == "Giovanni" },
        nouns: { note in
            Set(note.split { !$0.isLetter }.map(String.init)).intersection([
                "office", "station", "logo", "Street", "support", "flyers", "shop", "printer", "hotel", "Laura", "Friday", "March", "August",
            ])
        }
    )

    /// A meeting read in two parts, whose joining names pairs of notes.
    private func planningInTwoParts(
        task: String = "Luca: call the agency (this afternoon)", asked: @escaping @Sendable (String) -> Void = { _ in },
        joining: (any LanguageModel)? = nil,
        lookupLimit: Duration = .seconds(60), makeTagger: @escaping @Sendable (String) -> WordTagger?
    ) async throws -> Summary {
        let early = "SUMMARY:\nAbout the office.\n\nDECISIONS:\n- Take the office near the station\n- Keep the logo\n\nACTION ITEMS:\n- \(task)\n"
        let late = "SUMMARY:\nAbout the move.\n\nDECISIONS:\n- Take the office in Mazzini Street\n"
        var options = SummaryOptions(style: .meeting)
        options.outputLanguage = "en"
        // Room for about three of the five lines, so the meeting is read in two parts.
        let budget = TokenBudget(tokens: SummaryService.textInstructions(for: options).utf8.count / 4 + 130)
        let service = SummaryService(
            budget: budget, features: FeatureSet(enabled: [.ai]), makeTagger: makeTagger, lookupLimit: lookupLimit
        ) { instructions in
            asked(instructions ?? "")
            let joins = instructions?.contains("OVERTAKEN:") == true
            if joins, let joining { return joining }
            return MockLanguageModel(scriptedResponses: joins
                ? ["SUMMARY:\nWhere the office goes.\n\nOVERTAKEN:\n1 by 3\n2 by 1\n3 by 99"]
                : [early, late])
        }

        return try await service.summarise(planning, options: options)
    }

    @Test("a decision and its owner survive the joining of parts unless the model names the later note that takes their place")
    func joiningKeepsEveryNote() async throws {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let summary = try await planningInTwoParts(asked: { instructions in asked.withLock { $0.append(instructions) } }) { _ in Self.tagger }

        #expect(asked.withLock { $0.count } == 2)
        #expect(summary.text == """
        Where the office goes.

        ## Decisions

        - Keep the logo
        - Take the office in Mazzini Street
        """)
        #expect(summary.actionItems == ["Luca: call the agency (this afternoon)"])
    }

    private struct FailingModel: LanguageModel {
        var cancelsFirst = false

        func respond(history: [ChatTurn]) async throws -> String {
            if cancelsFirst { withUnsafeCurrentTask { $0?.cancel() } }
            throw URLError(cancelsFirst ? .cancelled : .networkConnectionLost)
        }
    }

    @Test("a meeting whose parts can't be joined keeps every note, whatever went wrong, but a cancelled one ends")
    func failedJoiningKeepsTheParts() async throws {
        let summary = try await planningInTwoParts(joining: FailingModel()) { _ in nil }
        #expect(summary.text == """
        About the office.

        About the move.

        ## Decisions

        - Take the office near the station
        - Keep the logo
        - Take the office in Mazzini Street
        """)
        #expect(summary.actionItems == ["Luca: call the agency (this afternoon)"])

        let cancelled = Task { try await planningInTwoParts(joining: FailingModel(cancelsFirst: true)) { _ in nil } }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test("without the system's word data, or with a system that never answers, every note stays as the model wrote it", .timeLimit(.minutes(1)))
    func notesStayWithoutTheTagger() async throws {
        let queues = OSAllocatedUnfairLock<[String]>(initialState: [])
        let never = DispatchSemaphore(value: 0)
        defer { never.signal() }
        let hasNoData: @Sendable (String) -> WordTagger? = { _ in nil }
        let neverAnswers: @Sendable (String) -> WordTagger? = { _ in
            let queue = String(cString: __dispatch_queue_get_label(nil))
            queues.withLock { $0.append(queue) }
            never.wait()
            return nil
        }
        for makeTagger in [hasNoData, neverAnswers] {
            let summary = try await planningInTwoParts(
                task: "Giovanni: call the agency (this afternoon)", lookupLimit: .milliseconds(50), makeTagger: makeTagger
            )
            #expect(summary.actionItems == ["Giovanni: call the agency (this afternoon)"])
            #expect(summary.text.hasSuffix("- Take the office near the station\n- Keep the logo\n- Take the office in Mazzini Street"))
        }
        let asked = queues.withLock { $0 }
        #expect(asked.count == 1, "one look for the whole summary")
        #expect(asked.allSatisfy { !$0.contains("cooperative") }, "never on the Swift pool")

        let named = try await planningInTwoParts(task: "Giovanni: call the agency (this afternoon)") { _ in Self.tagger }
        #expect(named.actionItems == ["call the agency (this afternoon)"])
    }

    @Test("a decision goes only for a later decision on the same thing, never for a person or a day they share, and a task never goes")
    func onlyADecisionOvertakes() {
        let parts = [
            SummaryDraft(
                text: "One.", decisions: ["Laura covers the support on Friday", "Print the flyers (Friday)", "Launch the shop in March"],
                openPoints: ["Whether the shop needs a second printer"], actionItems: ["Anna: send the budget to the client (Friday)"]
            ),
            SummaryDraft(
                text: "Two.", decisions: ["Laura books the hotel on Friday", "Buy a printer", "Close the shop in August"],
                openPoints: ["When to launch the shop"], actionItems: ["Anna: book the hotel for Rome"]
            ),
        ]
        let topics = MeetingSummary.Topics(of: parts, speakers: ["Laura", "Anna"], language: "en").asking(Self.tagger)
        func joined(_ overtaken: [Int: Int]) -> SummaryDraft {
            MeetingSummary.joined(parts, outcome: MeetingOutcome(text: "Both.", overtaken: overtaken), topics: topics)
        }
        let kept = joined([1: 5, 2: 5, 3: 8, 5: 1])
        #expect(kept.decisions == parts[0].decisions + parts[1].decisions)
        #expect(kept.openPoints.count == 2)
        let settled = joined([3: 7, 4: 6])
        #expect(settled.decisions == Array(parts[0].decisions.prefix(2)) + parts[1].decisions)
        #expect(settled.openPoints == parts[1].openPoints)
        #expect(settled.actionItems == parts[0].actionItems + parts[1].actionItems)
    }

    @Test("a short note keeps a task said in other words, and in a language that joins words or has no spaces")
    func shortNotesKeepTheirTasks() async throws {
        for (said, language, task) in [
            ("Call the dentist on Monday to move the appointment.", "en", "Schedule dentist appointment"),
            ("Domani mattina devo portare i bimbi a scuola prima delle otto.", "it", "Accompagnare i bambini a scuola"),
            ("Den Zahnarzttermin am Montag auf keinen Fall vergessen.", "de", "Termin beim Zahnarzt wahrnehmen"),
            ("记得星期一给牙医打电话，改一下预约的时间。", "zh", "联系诊所 重新安排就诊"),
            ("月曜日に歯医者に電話して予約を変更すること。", "ja", "クリニックへ 連絡する"),
        ] {
            let service = SummaryService(budget: TokenBudget(tokens: 3500), features: FeatureSet(enabled: [.ai])) { _ in
                MockLanguageModel(scriptedResponses: ["SUMMARY:\n\(said)\n\nACTION ITEMS:\n- \(task)\n"])
            }
            let note = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 6, text: said)], language: language, modelName: "stub")
            #expect(try await service.summarise(note).actionItems == [task])
        }
    }

    @Test("an owner or a date nobody said comes off the task, and so does the person who only asked for someone")
    func inventedOwnersComeOff() {
        let heard = MeetingSummary.Heard(planning, notesIn: "en").asking(Self.tagger)
        func item(_ line: String) -> String? { MeetingSummary.actionItem(from: line, heard: heard) }
        #expect(item("luca: call the agency (this afternoon)") == "Luca: call the agency (this afternoon)")
        #expect(item("Giovanni: call the agency (Tuesday)") == "call the agency")
        #expect(item("Laura: ask the movers what they charge") == "ask the movers what they charge")
        #expect(item("Call the agency at 10:30") == "Call the agency at 10:30")
        #expect(item("Luca: call the agency (3 PM)") == "Luca: call the agency (3 PM)")
        #expect(item("Urgent: call the agency") == "Urgent: call the agency")
        #expect(item("Luca: call the agency (day or time not specified)") == "Luca: call the agency")

        let volunteer = MeetingSummary.Heard(planning(ending: "Somebody should ask the movers what they charge. Fine, I'll do it myself."), notesIn: "en")
        #expect(MeetingSummary.actionItem(from: "Laura: ask the movers what they charge", heard: volunteer) == "Laura: ask the movers what they charge")
    }

    @Test("a wrapped decision stays one line and each of a list's lines stays its own, on the text path and the structured one")
    func notesKeepTheirLines() throws {
        let heard = MeetingSummary.Heard(planning, notesIn: "en")
        let draft = SummaryService.parse("""
        SUMMARY:
        About the office.

        DECISIONS:
        - Take the office in Mazzini Street
          and move in July
        - **Keep** the logo

        OPEN POINTS:
        - No decision on the price until June

        ACTION ITEMS:
        - (No action items were assigned)
        """, heard: heard)
        #expect(draft.decisions == ["Take the office in Mazzini Street and move in July", "Keep the logo"])
        #expect(draft.openPoints == ["No decision on the price until June"])
        #expect(draft.actionItems.isEmpty)
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else { return }
        let structured = GenerableMeetingSummary(
            summary: "About the office.", isAboutWork: true,
            decisions: ["Take the office in Mazzini Street\nand move in July\n- Keep the logo"], openPoints: ["No decision on the price until June"], actionItems: [], chapters: []
        ).draft(heard: heard)
        #expect(MeetingSummary.text(of: structured, language: "it") == MeetingSummary.text(of: draft, language: "it"))
        #endif
    }

    #if canImport(FoundationModels)
    @Test("small talk loses the points and tasks a model made up only when the model calls it that and lists no decision")
    func smallTalk() {
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else { return }
        let heard = MeetingSummary.Heard(planning, notesIn: "en")
        func read(isAboutWork: Bool, decisions: [String]) -> SummaryDraft {
            MeetingSummary.readWhole(GenerableMeetingSummary(
                summary: "A chat.", isAboutWork: isAboutWork, decisions: decisions, openPoints: ["Is the coffee any better?"],
                actionItems: [GenerableMeetingTask(task: "Fix the machine", owner: "Luca", byWhen: nil)], chapters: []
            ).draft(heard: heard))
        }
        let chat = read(isAboutWork: false, decisions: ["None"])
        #expect(chat.openPoints.isEmpty && chat.actionItems.isEmpty)
        for kept in [read(isAboutWork: true, decisions: []), read(isAboutWork: false, decisions: ["Buy a new machine"])] {
            #expect(kept.openPoints.count == 1 && kept.actionItems == ["Luca: Fix the machine"])
        }
    }
    #endif

    @Test("a greeting gets no chapters and no task the model made up, and a short note keeps its own")
    func greetingHasNoChapters() async throws {
        let model = MockLanguageModel(scriptedResponses: ["SUMMARY:\nTwo people check that they hear each other.\n\nCHAPTERS:\n00:00  Greeting\n\nACTION ITEMS:\n- None\n- Confirm the quality of the audio\n"])
        let service = SummaryService(budget: TokenBudget(tokens: 3500), features: FeatureSet(enabled: [.ai])) { _ in model }
        let summary = try await service.summarise(transcript([("Laura", "Hello, can you hear me?"), ("Luca", "Yes, I can.")]))
        #expect(summary.text == "Two people check that they hear each other.")
        #expect(summary.chapters.isEmpty)
        #expect(summary.actionItems.isEmpty)

        let note = SummaryService(budget: TokenBudget(tokens: 3500), features: FeatureSet(enabled: [.ai])) { _ in
            MockLanguageModel(scriptedResponses: ["SUMMARY:\nA note.\n\nACTION ITEMS:\n- Phone the dentist on Monday\n"])
        }
        let kept = try await note.summarise(transcript([("Laura", "Note to self, call the dentist on Monday to move the appointment.")]))
        #expect(kept.actionItems == ["Phone the dentist on Monday"])
    }

    @Test("renaming speakers renames the owners the tasks open with, in one pass, and nothing else in them")
    func renamingRenamesOwners() {
        var meeting = planning
        meeting.summary = Summary(text: "A move.", actionItems: ["Laura: ask Luca", "Luca: call Laura", "Luca B: wait", "Ask Laura: is it done?"])
        let renamed = meeting.renamingSpeakers(["Laura": "Luca", "Luca": "Anna"])
        #expect(renamed.summary?.actionItems == ["Luca: ask Luca", "Anna: call Laura", "Luca B: wait", "Ask Laura: is it done?"])
    }

    @Test("the names given while a summary was written are read from the lines each speaker said")
    func renamesSinceAnEarlierState() {
        let asked = planning
        #expect(asked.renamingSpeakers(["Laura": "Luca", "Luca": "Anna"]).speakerRenames(since: asked) == ["Laura": "Luca", "Luca": "Anna"])
        #expect(asked.assigningSpeaker("Anna", toSegments: [0]).speakerRenames(since: asked).isEmpty, "one turn given to another")
        #expect(asked.assigningSpeaker(nil, toSegments: [1, 3]).speakerRenames(since: asked).isEmpty, "a cleared name")

        var retranscribed = asked.renamingSpeakers(["Luca": "Anna"])
        retranscribed.segments.reverse()
        for index in retranscribed.segments.indices {
            retranscribed.segments[index].start += 0.4
            retranscribed.segments[index] = TranscriptSegment(
                id: index, start: retranscribed.segments[index].start, end: retranscribed.segments[index].end,
                text: retranscribed.segments[index].text, speaker: retranscribed.segments[index].speaker
            )
        }
        #expect(retranscribed.speakerRenames(since: asked) == ["Luca": "Anna"], "other lines under the same ids")
    }

    @Test("Automatic is Meeting only for a recorded meeting where more than one person speaks")
    func automaticSettles() {
        let automatic = SummaryOptions(style: .automatic)
        let alone = transcript([("Laura", "A note for myself."), ("Laura", "Another one.")])
        #expect(automatic.settled(for: planning, recordedAs: .meeting).style == .meeting)
        #expect(automatic.settled(for: planning, recordedAs: .transcription).style == .standard)
        #expect(automatic.settled(for: planning, recordedAs: nil).style == .standard)
        #expect(automatic.settled(for: alone, recordedAs: .meeting).style == .standard)
        #expect(SummaryOptions(style: .meeting).settled(for: alone, recordedAs: nil).style == .meeting)
    }
}
