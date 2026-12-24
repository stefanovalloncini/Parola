import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
import Testing
@testable import ParolaCore

@Suite("Summary parser")
struct SummaryServiceTests {
    /// Long enough to have chapters.
    private let talk = String(repeating: "We ship the patch on Friday. ", count: 12)

    @Test("the injected model maker answers instead of the on-device model")
    func injectedModelMaker() async throws {
        let model = MockLanguageModel(scriptedResponses: ["SUMMARY:\nA short recap.\n\nCHAPTERS:\n00:00  Opening lines\n"])
        let service = SummaryService(budget: TokenBudget(tokens: 3500), makeModel: { _ in model })
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 4, text: talk)],
            language: "en",
            modelName: "stub"
        )

        let summary = try await service.summarise(transcript)

        #expect(summary.text == "A short recap.")
        #expect(summary.chapters.map(\.title) == ["Opening lines"])
        let histories = await model.receivedHistories
        #expect(histories.count == 1)
    }

    @Test("a chapter a model places after the transcript ends is dropped")
    func chapterPastTheEndIsDropped() async throws {
        let model = MockLanguageModel(scriptedResponses: ["SUMMARY:\nA short recap.\n\nCHAPTERS:\n00:01  Opening\n04:11  Invented\n"])
        let service = SummaryService(budget: TokenBudget(tokens: 3500), makeModel: { _ in model })
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 4, text: talk)],
            language: "en",
            modelName: "stub"
        )

        let summary = try await service.summarise(transcript)

        #expect(summary.chapters.map(\.title) == ["Opening"])
    }

    @Test("the model maker is handed the summary instructions for the options it runs with")
    func injectedMakerGetsInstructions() async throws {
        let recorder = InstructionRecorder()
        let model = MockLanguageModel(scriptedResponses: ["SUMMARY:\nRecap.\n"])
        let service = SummaryService(budget: TokenBudget(tokens: 3500), makeModel: { instructions in
            await recorder.record(instructions)
            return model
        })
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 4, text: "We ship the patch on Friday.")],
            language: "en",
            modelName: "stub"
        )

        _ = try await service.summarise(transcript, options: SummaryOptions(actionItems: true))

        #expect(await recorder.last?.contains("ACTION ITEMS:") == true)
    }

    @Test("with action items off, a model that writes them anyway still gets none into the summary")
    func actionItemsOffIsHonoured() async throws {
        let reply = "SUMMARY:\nA short recap.\n\nACTION ITEMS:\n- [Alice] Send the deck [by Friday]\n"
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 4, text: "Alice sends the deck on Friday.")],
            language: "en",
            modelName: "stub"
        )

        let off = try await SummaryService(budget: TokenBudget(tokens: 3500), makeModel: { _ in MockLanguageModel(scriptedResponses: [reply]) })
            .summarise(transcript, options: SummaryOptions(actionItems: false))
        #expect(off.text == "A short recap.")
        #expect(off.actionItems.isEmpty)

        let on = try await SummaryService(budget: TokenBudget(tokens: 3500), makeModel: { _ in MockLanguageModel(scriptedResponses: [reply]) })
            .summarise(transcript, options: SummaryOptions(actionItems: true))
        #expect(on.actionItems == ["[Alice] Send the deck [by Friday]"])
    }

    @Test("with action items off, a summary built in windows keeps none from any window or the reduce")
    func actionItemsOffAcrossWindows() async throws {
        let reply = "SUMMARY:\nPart recap.\n\nACTION ITEMS:\n- Send the deck\n"
        let model = MockLanguageModel(scriptedResponses: Array(repeating: reply, count: 8))
        let transcript = Transcript(
            segments: (0..<6).map {
                TranscriptSegment(id: $0, start: Double($0 * 10), end: Double($0 * 10 + 9), text: "Line \($0) of a long talk about the deck.")
            },
            language: "en",
            modelName: "stub"
        )

        let summary = try await SummaryService(budget: TokenBudget(tokens: 40), makeModel: { _ in model })
            .summarise(transcript, options: SummaryOptions(actionItems: false))

        #expect(await model.receivedHistories.count > 1)
        #expect(summary.actionItems.isEmpty)
    }

    @Test("a summary saved before Parola could pick a model reads as the on-device one")
    func legacySummaryDecodesOnDevice() throws {
        let legacy = #"{"text":"Un riassunto","chapters":[]}"#
        let decoded = try JSONDecoder().decode(Summary.self, from: Data(legacy.utf8))
        #expect(decoded.provider == Summary.onDeviceProvider)

        let stamped = Summary(text: "Un riassunto", provider: "Ollama · llama3.2:3b")
        let roundTripped = try JSONDecoder().decode(Summary.self, from: try JSONEncoder().encode(stamped))
        #expect(roundTripped.provider == "Ollama · llama3.2:3b")
    }

    @Test("clock parsing handles MM:SS and H:MM:SS")
    func clock() {
        #expect(SummaryService.parseClock("01:30") == 90)
        #expect(SummaryService.parseClock("1:02:03") == 3723)
        #expect(SummaryService.parseClock("not a time") == nil)
    }

    @Test("clock parsing rejects non-finite, non-decimal, and out-of-range times", arguments: [
        "0:inf",
        "0:nan",
        "0:1e3",
        "0:0x1p4",
        "0:-5",
        "1:00:inf",
        "-5:00",
        "99999999:00",
        "1000:00:01",
    ])
    func clockRejectsPoison(_ input: String) {
        #expect(SummaryService.parseClock(input) == nil)
    }

    @Test("chapter line parses timestamp + title")
    func chapter() {
        let c = SummaryService.parseChapter("00:30 Opening greetings")
        #expect(c?.title == "Opening greetings")
        #expect(c?.start == 30)
    }

    @Test("chapter line handles bullet prefixes")
    func chapterBullet() {
        let c = SummaryService.parseChapter("- 01:15 Speaker introduces topic")
        #expect(c?.title == "Speaker introduces topic")
        #expect(c?.start == 75)

        let dot = SummaryService.parseChapter("• 01:15 Speaker introduces topic")
        #expect(dot?.title == "Speaker introduces topic")
        #expect(dot?.start == 75)
    }

    @Test("chapter line separated by a tab still parses")
    func chapterTabSeparated() {
        let c = SummaryService.parseChapter("00:30\tOpening greetings")
        #expect(c?.title == "Opening greetings")
        #expect(c?.start == 30)
    }

    @Test("chapter title strips surrounding bullets and quotes")
    func chapterCleansTitle() {
        let quoted = SummaryService.parseChapter("00:30 - \"Welcome\"")
        #expect(quoted?.title == "Welcome")

        let dashed = SummaryService.parseChapter("02:00 — Discussion")
        #expect(dashed?.title == "Discussion")
    }

    @Test("chapter line with a bold-markdown timestamp still parses")
    func chapterBoldTimestamp() {
        let bold = SummaryService.parseChapter("**00:00** Welcome and intro")
        #expect(bold?.title == "Welcome and intro")
        #expect(bold?.start == 0)

        let wholeLine = SummaryService.parseChapter("**01:30 Roadmap review**")
        #expect(wholeLine?.title == "Roadmap review")
        #expect(wholeLine?.start == 90)

        let underscored = SummaryService.parseChapter("_02:10_ Closing thoughts")
        #expect(underscored?.title == "Closing thoughts")
        #expect(underscored?.start == 130)
    }

    @Test("chapter line with a bracketed or parenthesized timestamp still parses")
    func chapterBracketedTimestamp() {
        let bracketed = SummaryService.parseChapter("[00:00] Welcome and intro")
        #expect(bracketed?.title == "Welcome and intro")
        #expect(bracketed?.start == 0)

        let parenthesized = SummaryService.parseChapter("(01:30) Roadmap review")
        #expect(parenthesized?.title == "Roadmap review")
        #expect(parenthesized?.start == 90)
    }

    @Test("chapter line with an ordered-list marker still parses")
    func chapterNumberedMarker() {
        let dotted = SummaryService.parseChapter("1. 00:00 Welcome and intro")
        #expect(dotted?.title == "Welcome and intro")
        #expect(dotted?.start == 0)

        let parenthesized = SummaryService.parseChapter("2) 05:30 How WhisperKit works")
        #expect(parenthesized?.title == "How WhisperKit works")
        #expect(parenthesized?.start == 330)

        let multiDigit = SummaryService.parseChapter("10. 12:00 Wrap up")
        #expect(multiDigit?.title == "Wrap up")
        #expect(multiDigit?.start == 720)

        let decimal = SummaryService.parseChapter("3.5 hours of footage")
        #expect(decimal == nil)
    }

    @Test("chapter line with stacked list markers still parses")
    func chapterStackedMarkers() {
        let numberThenDash = SummaryService.parseChapter("1. - 00:00 Welcome and intro")
        #expect(numberThenDash?.title == "Welcome and intro")
        #expect(numberThenDash?.start == 0)

        let dashThenNumber = SummaryService.parseChapter("- 2) 05:30 How WhisperKit works")
        #expect(dashThenNumber?.title == "How WhisperKit works")
        #expect(dashThenNumber?.start == 330)
    }

    @Test("full response parse recovers numbered chapter markers")
    func numberedChapters() {
        let response = """
        SUMMARY:
        The speaker walks through the release plan.

        CHAPTERS:
        1. 00:00 Welcome and intro
        2. 00:45 How WhisperKit works
        3. 02:10 Closing thoughts
        """
        let summary = SummaryService.parse(response)
        #expect(summary.chapters.map(\.start) == [0, 45, 130])
        #expect(summary.chapters.map(\.title) == ["Welcome and intro", "How WhisperKit works", "Closing thoughts"])
    }

    @Test("full response parse extracts summary + chapters")
    func fullResponse() {
        let response = """
        SUMMARY:
        The speaker introduces Parola and explains how on-device transcription works.

        CHAPTERS:
        00:00 Welcome and intro
        00:45 How WhisperKit works
        02:10 Closing thoughts
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text.contains("Parola"))
        #expect(summary.chapters.count == 3)
        #expect(summary.chapters[0].start == 0)
        #expect(summary.chapters[1].start == 45)
        #expect(summary.chapters[2].start == 130)
    }

    @Test("malformed CHAPTERS section yields empty list, summary intact")
    func malformed() {
        let response = """
        SUMMARY:
        A one-sentence summary.

        CHAPTERS:
        garbage line
        another garbage line
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "A one-sentence summary.")
        #expect(summary.chapters.isEmpty)
    }

    @Test("a chapter line with a malformed timestamp is dropped, valid ones kept")
    func dropsMalformedChapterTime() {
        let response = """
        SUMMARY:
        A summary.

        CHAPTERS:
        00:00 Good intro
        0:inf Poisoned chapter
        01:30 Good outro
        """
        let summary = SummaryService.parse(response)
        #expect(summary.chapters.map(\.title) == ["Good intro", "Good outro"])
    }

    @Test("two-paragraph summary preserves both paragraphs joined by a blank line")
    func twoParagraphSummary() {
        let response = """
        SUMMARY:
        First paragraph sentence.

        Second paragraph sentence.

        CHAPTERS:
        00:00 Intro
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text.contains("First paragraph"))
        #expect(summary.text.contains("Second paragraph"))
        #expect(summary.text.contains("\n\n"))
    }

    @Test("summary collapses inner whitespace runs without losing paragraph breaks")
    func collapsesInnerWhitespace() {
        let response = """
        SUMMARY:
        The   speaker    paused.

        Then they\tcontinued.

        CHAPTERS:
        00:00 Intro
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "The speaker paused.\n\nThen they continued.")
    }

    @Test("headings and list items keep their lines, wrapped sentences are joined")
    func keepsHeadingsAndLists() {
        let summary = SummaryService.parse("""
        SUMMARY:
        ## The light
        The keeper has looked after it
        for nineteen years.
        - Hinges
          • brass, not
            steel
        2. Paint

        CHAPTERS:
        00:00 Intro
        """)
        #expect(summary.text == "## The light\nThe keeper has looked after it for nineteen years.\n- Hinges\n  - brass, not steel\n2. Paint")
    }

    @Test("headings a model translated still split the reply, and the same words elsewhere stay in the summary")
    func translatedHeadings() {
        let summary = SummaryService.parse("""
        ### Riepilogo
        La festa si terrà il dodici giugno.

        Azioni:
        Le azioni della cassa non cambiano.

        ### Capitoli
        00:15 Festa finale
        00:39 Data scelta

        Azioni da effettuare:
        - Contattare il custode

        Ci si rivede a settembre.
        """)
        #expect(summary.text == "La festa si terrà il dodici giugno.\n\nAzioni: Le azioni della cassa non cambiano.\n\nCi si rivede a settembre.")
        #expect(summary.chapters.map(\.start) == [15, 39])
        #expect(summary.actionItems == ["Contattare il custode"])
    }

    @Test("after translated chapters the tasks' heading needs no colon, and before them it does")
    func translatedTasksWithoutColon() {
        let after = SummaryService.parse("Riassunto\nLa festa è il dodici.\n\nCapitoli\n00:17  La festa\n\nAzioni\n- Contattare il custode")
        #expect(after.text == "La festa è il dodici.")
        #expect(after.actionItems == ["Contattare il custode"])
        let before = SummaryService.parse("La festa è il dodici.\n\nAzioni\n- Contattare il custode")
        #expect(before.text == "La festa è il dodici.\n\nAzioni\n- Contattare il custode")
        #expect(before.actionItems.isEmpty)
    }

    @Test("bold markdown section headers are still recognized")
    func boldMarkdownHeaders() {
        let response = """
        **SUMMARY:**
        The team reviewed the roadmap.

        **CHAPTERS:**
        00:00 Intro
        01:30 Roadmap
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "The team reviewed the roadmap.")
        #expect(summary.chapters.map(\.start) == [0, 90])
    }

    @Test("markdown header (##) section markers are recognized")
    func atxMarkdownHeaders() {
        let response = """
        ## SUMMARY:
        A short recap.

        ## CHAPTERS:
        00:00 Start
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "A short recap.")
        #expect(summary.chapters.first?.title == "Start")
    }

    @Test("headers without a colon, as small local models write them, still split the reply", arguments: [
        "SUMMARY\nThe team agreed to film on Saturday.\n\nCHAPTERS\n00:08 Launch video\n00:20 Filming\n\nACTION ITEMS\n- Buy a clip-on mic",
        "**Summary** The team agreed to film on Saturday.\n\n**Chapters**\n00:08 Launch video\n00:20 Filming\n\n**Action Items**\n- Buy a clip-on mic",
    ])
    func colonlessHeaders(response: String) {
        let summary = SummaryService.parse(response)
        #expect(summary.text == "The team agreed to film on Saturday.")
        #expect(summary.chapters.map(\.start) == [8, 20])
        #expect(summary.actionItems == ["Buy a clip-on mic"])
    }

    @Test("a summary that opens with the word Summary in prose keeps it")
    func summaryWordInProseIsNotAHeader() {
        let summary = SummaryService.parse("Summary judgment was the main topic of the call.")
        #expect(summary.text == "Summary judgment was the main topic of the call.")
    }

    @Test("inline summary text after a bold header is captured without the markdown")
    func boldHeaderInlineText() {
        let response = """
        **SUMMARY:** It went well.

        CHAPTERS:
        00:00 Begin
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "It went well.")
    }

    @Test("a reply that never writes SUMMARY: is all summary, not an empty one")
    func headerlessReplyIsTheSummary() {
        let response = """
        The team went through the roadmap and agreed to ship the beta on Friday.

        Budget was left for the next call.

        ACTION ITEMS:
        - Send the deck

        CHAPTERS:
        00:00 Roadmap
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "The team went through the roadmap and agreed to ship the beta on Friday.\n\nBudget was left for the next call.")
        #expect(summary.actionItems == ["Send the deck"])
        #expect(summary.chapters.map(\.title) == ["Roadmap"])
    }

    @Test("an explicit SUMMARY: section replaces anything said before it")
    func summarySectionBeatsThePreamble() {
        let response = """
        Sure! Here is the summary you asked for.

        SUMMARY:
        The team agreed to ship on Friday.

        CHAPTERS:
        00:00 Intro
        """
        let summary = SummaryService.parse(response)
        #expect(summary.text == "The team agreed to ship on Friday.")
        #expect(summary.chapters.map(\.title) == ["Intro"])
    }

    @Test("summarise injects an external model so callers can swap providers")
    func summariseWithInjectedModel() async throws {
        let model = MockLanguageModel(scriptedResponses: ["""
        SUMMARY:
        It was a meeting.

        CHAPTERS:
        00:00 Start
        """])
        let service = SummaryService()
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: talk)],
            language: "en",
            modelName: "tiny"
        )
        let summary = try await service.summarise(transcript, model: model)
        #expect(summary.text == "It was a meeting.")
        #expect(summary.chapters.first?.title == "Start")
    }

    @Test("Transcript stores summary and round-trips through Codable")
    func transcriptRoundTrip() throws {
        var t = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi")],
            language: "en",
            modelName: "tiny"
        )
        t.summary = Summary(text: "Greeting.", chapters: [Chapter(title: "Hello", start: 0)])
        let data = try JSONEncoder().encode(t)
        let decoded = try JSONDecoder().decode(Transcript.self, from: data)
        #expect(decoded.summary?.text == "Greeting.")
        #expect(decoded.summary?.chapters.first?.title == "Hello")
    }

    @Test("Transcript keeps chapters of its own through Codable, and older JSON without them still decodes")
    func transcriptChaptersRoundTrip() throws {
        let t = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi")],
            language: "en",
            modelName: "tiny",
            chapters: [Chapter(title: "Hello", start: 0)]
        )
        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(t))
        #expect(decoded.chapters?.map(\.title) == ["Hello"])
        #expect(decoded.summary == nil)

        let older = Data(#"{"segments":[],"language":"en","modelName":"tiny"}"#.utf8)
        #expect(try JSONDecoder().decode(Transcript.self, from: older).chapters == nil)
    }
}

#if canImport(FoundationModels)
@Suite("Structured summary")
struct GenerableSummaryTests {
    @Test("an answer cut off at its limit is asked for again as plain text")
    func cutOffAnswerIsUnfinished() {
        guard #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) else { return }
        let cut = GeneratedContent.ParsingError(rawContent: #"{"chapters": [{"start": "00:00""#, debugDescription: "no summary")

        #expect(SummaryService.isUnfinished(cut))
        #expect(!SummaryService.isUnfinished(CancellationError()))
    }

    @Test("chapter clock strings become seconds, and one that isn't a time is dropped")
    func clockStringsBecomeSeconds() {
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else { return }
        let generated = GenerableSummary(
            chapters: [
                GenerableChapter(start: "19:30", title: "Budget"),
                GenerableChapter(start: "1:02:03", title: "Wrap up"),
                GenerableChapter(start: "soon", title: "Nowhere")
            ],
            actionItems: [],
            summary: " A recap. "
        )

        let summary = generated.draft

        #expect(summary.chapters.map(\.start) == [1170, 3723])
        #expect(summary.chapters.map(\.title) == ["Budget", "Wrap up"])
    }
}
#endif

private actor InstructionRecorder {
    private(set) var last: String?
    func record(_ instructions: String?) { last = instructions }
}
