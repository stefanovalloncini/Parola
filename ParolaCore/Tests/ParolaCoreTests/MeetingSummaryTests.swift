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

    @Test("a decision and its owner survive the joining of parts unless the model names the later note that takes their place")
    func joiningKeepsEveryNote() async throws {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let early = "SUMMARY:\nAbout the office.\n\nDECISIONS:\n- Take the office near the station\n- Keep the logo\n\nACTION ITEMS:\n- Luca: call the agency (this afternoon)\n"
        let late = "SUMMARY:\nAbout the move.\n\nDECISIONS:\n- Take the office in Mazzini Street\n"
        var options = SummaryOptions(style: .meeting)
        options.outputLanguage = "en"
        // Room for about three of the five lines, so the meeting is read in two parts.
        let budget = TokenBudget(tokens: SummaryService.textInstructions(for: options).utf8.count / 4 + 130)
        let service = SummaryService(budget: budget, features: FeatureSet(enabled: [.ai])) { instructions in
            asked.withLock { $0.append(instructions ?? "") }
            let joins = instructions?.contains("OVERTAKEN:") == true
            return MockLanguageModel(scriptedResponses: joins
                ? ["SUMMARY:\nWhere the office goes.\n\nOVERTAKEN:\n1 by 4\n2 by 1\n3 by 99\n4 by 1"]
                : [early, late])
        }

        let summary = try await service.summarise(planning, options: options)

        #expect(asked.withLock { $0.count } == 2)
        #expect(summary.text == """
        Where the office goes.

        ## Decisions

        - Keep the logo
        - Take the office in Mazzini Street
        """)
        #expect(summary.actionItems == ["Luca: call the agency (this afternoon)"])
    }

    @Test("an owner or a date nobody said comes off the task, and so does the person who only asked for someone")
    func inventedOwnersComeOff() {
        let heard = MeetingSummary.Heard(planning, notesIn: "en")
        func item(_ line: String) -> String? { MeetingSummary.actionItem(from: line, heard: heard) }
        #expect(item("luca: call the agency (this afternoon)") == "Luca: call the agency (this afternoon)")
        #expect(item("Giovanni: call the agency (Tuesday)") == "call the agency")
        #expect(item("Laura: ask the movers what they charge") == "ask the movers what they charge")
        #expect(item("Call the agency at 10:30") == "Call the agency at 10:30")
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
