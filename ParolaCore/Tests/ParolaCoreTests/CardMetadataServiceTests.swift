import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
import os
import Testing
@testable import ParolaCore

@Suite("Card metadata service", .serialized)
struct CardMetadataServiceTests {
    private func transcript(_ text: String) -> ParolaCore.Transcript {
        ParolaCore.Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: text)],
            language: "it", modelName: "m", sourceURL: URL(fileURLWithPath: "/tmp/a.wav")
        )
    }

    /// The store is process-global and swift-testing runs suites in parallel: the lease keeps the
    /// install, the run and the clear from interleaving with another suite's mocks.
    private func withMock(
        _ response: MockLanguageModelResponse,
        _ body: @Sendable () async throws -> Void
    ) async throws {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            await MockLanguageModelStore.shared.install(provider: .foundation, response: response)
            do {
                try await body()
            } catch {
                await MockLanguageModelStore.shared.clear()
                throw error
            }
            await MockLanguageModelStore.shared.clear()
        }
    }

    @Test("parses a two-line mock reply into title and summary")
    func parsesMock() async throws {
        try await withMock(
            MockLanguageModelResponse(text: "\"Riunione fornitori.\"\nDistinta base e ordini al magazzino per i sensori.\n")
        ) {
            let meta = try await CardMetadataService.generate(
                for: transcript("Buongiorno, oggi parliamo della distinta base e degli ordini al magazzino per i sensori.")
            )
            #expect(meta == CardMetadata(title: "Riunione fornitori", summary: "Distinta base e ordini al magazzino per i sensori."))
        }
    }

    @Test("refuses transcripts under the minimum length")
    func tooShort() async {
        await #expect(throws: CardMetadataService.Failure.tooShort) {
            _ = try await CardMetadataService.generate(for: transcript("Ciao."))
        }
    }

    @Test("refuses when the AI feature is off")
    func featureOff() async {
        let features = FeatureSet(enabled: [])
        await #expect(throws: CardMetadataService.Failure.featureDisabled) {
            _ = try await CardMetadataService.generate(for: transcript(String(repeating: "parola ", count: 20)), features: features)
        }
    }

    @Test("sanitizers strip quotes, trailing punctuation and extra lines")
    func sanitizers() {
        #expect(CardMetadata.sanitizedTitle("  \"Weekly sync.\"\nmore ") == "Weekly sync")
        #expect(CardMetadata.sanitizedSummary("First sentence here.\nSecond line") == "First sentence here.")
        #expect(CardMetadata.sanitizedSummary(String(repeating: "x", count: 200)).count == 160)
    }

    @Test("Markdown comes off as patterns, so titles with # or * in them survive")
    func markdownPatterns() {
        let meta = CardMetadataService.parse("**Cyber Security Impact**  \nThe recording discusses how computer security affects daily life.")
        #expect(meta == CardMetadata(title: "Cyber Security Impact", summary: "The recording discusses how computer security affects daily life."))
        #expect(CardMetadata.sanitizedTitle("## Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("Introduction to C#") == "Introduction to C#")
        #expect(CardMetadata.sanitizedTitle("F# for data work") == "F# for data work")
        #expect(CardMetadata.sanitizedTitle("Learning F#") == "Learning F#")
        #expect(CardMetadata.sanitizedTitle("#1 Priority for Q3") == "#1 Priority for Q3")
        #expect(CardMetadata.sanitizedTitle("Intro to **Cryptography**") == "Intro to Cryptography")
        #expect(CardMetadata.sanitizedTitle("__Weekly sync__") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("*Weekly sync*") == "Weekly sync")
        #expect(CardMetadata.sanitizedSummary("**Plans** for the week, by **team**.") == "Plans for the week, by team.")
    }

    @Test("labels, numbering and «» quotes come off a reply's lines")
    func labelsAndNumbering() {
        #expect(CardMetadata.sanitizedTitle("Line 1: Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("**Title:** Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("**Title**: Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("Titolo: Riunione fornitori") == "Riunione fornitori")
        #expect(CardMetadata.sanitizedTitle("1. Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("2) Weekly sync") == "Weekly sync")
        #expect(CardMetadata.sanitizedTitle("«Riunione fornitori»") == "Riunione fornitori")
        #expect(CardMetadata.sanitizedTitle("2001: A Space Odyssey") == "2001: A Space Odyssey")
        #expect(CardMetadata.sanitizedSummary("Summary: Plans for the week.") == "Plans for the week.")
        #expect(CardMetadata.sanitizedSummary("Riassunto: Ordini al magazzino.") == "Ordini al magazzino.")
        #expect(CardMetadata.sanitizedSummary("Line 2: Plans for the week.") == "Plans for the week.")

        let expected = CardMetadata(title: "Weekly sync", summary: "Plans for the week.")
        #expect(CardMetadataService.parse("Here's a title and a summary:\nWeekly sync\nPlans for the week.") == expected)
        #expect(CardMetadataService.parse("**Title:**\nWeekly sync\n**Summary:**\nPlans for the week.") == expected)
        #expect(CardMetadataService.parse("1. Weekly sync\n2. Plans for the week.") == expected)
    }

    @Test("a take up to twice the budget sends its opening, as before")
    func shortTakeExcerptIsTheOpening() {
        let budget = CardMetadataService.excerptCharacters
        let fits = String(repeating: "parola ", count: budget / 7).trimmingCharacters(in: .whitespaces)
        #expect(CardMetadataService.excerpt(of: fits) == fits)
        let exact = String(repeating: "x", count: budget)
        #expect(CardMetadataService.excerpt(of: exact) == exact)
        let justOver = String(repeating: "y", count: budget) + "z"
        #expect(CardMetadataService.excerpt(of: justOver) == String(justOver.prefix(budget)))
        let twice = String(repeating: "parola ", count: budget * 2 / 7)
        #expect(CardMetadataService.excerpt(of: twice) == String(twice.prefix(budget)))
    }

    @Test("a long take sends whole-word stretches from its opening to its close, within the same budget")
    func longTakeExcerptSpreadsAcrossTheTake() throws {
        let words = (0..<3000).map { "w\($0)" }
        let excerpt = CardMetadataService.excerpt(of: words.joined(separator: " "))
        #expect(excerpt.count <= CardMetadataService.excerptCharacters)

        let windows = excerpt.components(separatedBy: CardMetadataService.excerptGap)
        #expect(windows.count == CardMetadataService.excerptWindows)
        let numbers = try windows.map { window in
            try window.split(separator: " ").map { try #require(Int($0.dropFirst())) }
        }
        #expect(numbers.first?.first == 0)
        #expect(numbers.last?.last == 2999)
        for (window, next) in zip(numbers, numbers.dropFirst()) {
            #expect(window == Array(try #require(window.first)...(try #require(window.last))))
            #expect(try #require(window.last) < (try #require(next.first)) - 1)
        }
        let middle = try #require(numbers[1].first)
        #expect((800...1200).contains(middle))
    }

    @Test("a long take with no spaces still spreads, cut by characters")
    func longTakeWithoutWhitespace() {
        let text = String(repeating: "あいうえおかきくけこ", count: 800)
        let excerpt = CardMetadataService.excerpt(of: text)
        #expect(excerpt.count <= CardMetadataService.excerptCharacters)
        let windows = excerpt.components(separatedBy: CardMetadataService.excerptGap)
        #expect(windows.count == CardMetadataService.excerptWindows)
        #expect(windows.allSatisfy { !$0.isEmpty && text.contains($0) })
        #expect(text.hasPrefix(windows[0]))
        #expect(text.hasSuffix(windows[3]))
    }

    @Test("emoji and combining accents are never split")
    func excerptKeepsGraphemesWhole() {
        let family = "👩‍👩‍👧‍👦"
        let cafe = "cafe\u{301}"
        let words = (0..<3000).map { $0.isMultiple(of: 2) ? family : cafe }
        let excerpt = CardMetadataService.excerpt(of: words.joined(separator: " "))
        #expect(excerpt.count <= CardMetadataService.excerptCharacters)
        for window in excerpt.components(separatedBy: CardMetadataService.excerptGap) {
            #expect(window.split(separator: " ").allSatisfy { $0 == family || $0 == cafe })
        }
        let packed = String(repeating: family, count: 7000)
        #expect(CardMetadataService.excerpt(of: packed).filter { $0 != "\n" && $0 != "…" }.allSatisfy { String($0) == family })
    }

    @Test("the model picked for titles reads the spread excerpt of a long take")
    func longTakeReachesTheModelSpread() async throws {
        let seen = StubModel.Seen()
        let words = (0..<3000).map { "w\($0)" }
        let long = ParolaCore.Transcript(
            segments: words.enumerated().map { TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset + 1), text: $0.element) },
            language: "en", modelName: "m", sourceURL: URL(fileURLWithPath: "/tmp/a.wav")
        )
        _ = try await CardMetadataService.generate(for: long, features: .all, makeModel: { _ in StubModel(reply: "A\nB", seen: seen) })
        let prompt = try #require(seen.all.first)
        #expect(prompt == CardMetadataService.excerpt(of: long.text))
        #expect(prompt.hasSuffix("w2999"))
    }

    @Test("the JSON request carries the same custom prompts and the title to avoid")
    func jsonInstructions() {
        let prompts = CardMetadataPrompts(title: "a title mentioning the client's name", summary: "a summary noting the next steps")
        let instructions = CardMetadataService.jsonInstructions(prompts, avoiding: "Riunione fornitori")
        #expect(instructions.contains("JSON"))
        #expect(instructions.contains("a title mentioning the client's name"))
        #expect(instructions.contains("a summary noting the next steps"))
        #expect(instructions.contains("Riunione fornitori"))
        #expect(CardMetadataService.jsonInstructions(CardMetadataPrompts()).contains("3 to 6 words"))
    }

    @Test("an apology reads as a refusal, a title that merely starts with I doesn't")
    func refusalLooks() {
        for text in ["I'm sorry, but I can't help with that request.", "I cannot respond to this.", "I can’t help with that.",
                     "As an AI, I don't summarise this.", "Mi dispiace, non posso aiutarti.", "Non posso rispondere.", "\"I'm sorry\""] {
            #expect(CardMetadata.looksLikeRefusal(text), "\(text)")
        }
        for text in ["Introduction to Cryptography", "I Robot and Asimov's laws", "Incident review"] {
            #expect(!CardMetadata.looksLikeRefusal(text), "\(text)")
        }
    }

    private final class Calls: Sendable {
        private let names = OSAllocatedUnfairLock(initialState: [String]())
        func record(_ name: String) { names.withLock { $0.append(name) } }
        var all: [String] { names.withLock { $0 } }
    }

    #if canImport(FoundationModels)
    @Test("a refused or blocked structured card is asked again as JSON; any other failure is not")
    func declinedStructuredCardFallsBackToJSON() async throws {
        guard #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) else { return }
        let reply = #"{"title": "**Cyber Security Impact**", "summary": "How computer security affects daily life."}"#
        let declined: [any Error] = [
            LanguageModelError.refusal(.init(explanation: "", debugDescription: "May contain sensitive content")),
            LanguageModelError.guardrailViolation(.init(debugDescription: "")),
        ]
        for error in declined {
            let calls = Calls()
            let meta = try await CardMetadataService.answer(
                structured: { calls.record("structured"); throw error },
                asJSON: { calls.record("json"); return "```json\n\(reply)\n```" }
            )
            #expect(meta == CardMetadata(title: "Cyber Security Impact", summary: "How computer security affects daily life."))
            #expect(calls.all == ["structured", "json"])
        }

        let busy = LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: ""))
        let calls = Calls()
        await #expect(throws: LanguageModelError.self) {
            _ = try await CardMetadataService.answer(
                structured: { calls.record("structured"); throw busy },
                asJSON: { calls.record("json"); return reply }
            )
        }
        #expect(calls.all == ["structured"])

        let structured = CardMetadata(title: "Weekly sync", summary: "Plans for the week.")
        let answered = try await CardMetadataService.answer(structured: { structured }, asJSON: { reply })
        #expect(answered == structured)
    }

    @Test("a JSON answer that apologises, isn't JSON or misses a field keeps the first refusal")
    func refusedJSONKeepsTheRefusal() async throws {
        guard #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) else { return }
        let refusal = LanguageModelError.refusal(.init(explanation: "", debugDescription: "May contain sensitive content"))
        let replies = [
            "I'm sorry, but I can't help with that request.",
            "Cyber Security Impact\nHow computer security affects daily life.",
            #"{"title": "I'm sorry", "summary": "I can't help with that request."}"#,
            #"{"title": "Cyber Security Impact", "summary": "Mi dispiace, non posso aiutarti."}"#,
            #"{"title": "Cyber Security Impact"}"#,
            #"{"title": "", "summary": "How computer security affects daily life."}"#,
        ]
        for reply in replies {
            let thrown = await #expect(throws: LanguageModelError.self) {
                _ = try await CardMetadataService.answer(structured: { throw refusal }, asJSON: { reply })
            }
            if case .refusal? = thrown {} else { Issue.record("\(reply) didn't keep the refusal") }
        }
    }

    @Test("a run abandoned while the structured card was refused never asks again")
    func cancelledRunAsksNothingMore() async throws {
        guard #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) else { return }
        let refusal = LanguageModelError.refusal(.init(explanation: "", debugDescription: ""))
        let calls = Calls()
        let run = Task {
            try await CardMetadataService.answer(
                structured: {
                    calls.record("structured")
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw refusal
                },
                asJSON: { calls.record("json"); return "{}" }
            )
        }
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        #expect(calls.all == ["structured"])
    }

    @Test("a title is asked for in the recording's language by name, unless the words and the transcript disagree")
    func languageIsNamed() {
        let words = "Una nota prima che mi dimentichi: il video si apre sulla scrivania vuota."

        #expect(CardMetadataService.writtenLanguage(of: words, heard: "it") == "it")
        #expect(CardMetadataService.writtenLanguage(of: words, heard: "it-IT") == "it")
        #expect(CardMetadataService.writtenLanguage(of: words, heard: "en") == nil)
        #expect(CardMetadataService.textInstructions(.init(), language: "it").contains("in Italian"))
        #expect(CardMetadataService.jsonInstructions(.init(), language: "it").contains("in Italian"))
    }

    @Test("asking again for fresh wording samples the JSON fallback as freely as the structured card")
    func freshWordingOptions() {
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else { return }
        let fresh = CardMetadataService.options(freshWording: true), usual = CardMetadataService.options(freshWording: false)

        #expect(fresh.samplingMode == .random(top: 40))
        #expect(fresh.temperature == 1)
        #expect(usual.samplingMode == nil)
        #expect(usual.temperature == nil)
        #expect(fresh.maximumResponseTokens != nil && usual.maximumResponseTokens != nil)
    }

    @Test("only a refusal or a safety stop counts as declined")
    func declinedCases() {
        guard #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) else { return }
        #expect(LanguageModelFactory.isDeclined(LanguageModelError.refusal(.init(explanation: "", debugDescription: ""))))
        #expect(LanguageModelFactory.isDeclined(LanguageModelError.guardrailViolation(.init(debugDescription: ""))))
        #expect(!LanguageModelFactory.isDeclined(LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: ""))))
        #expect(!LanguageModelFactory.isDeclined(LanguageModelError.timeout(.init(debugDescription: ""))))
        #expect(!LanguageModelFactory.isDeclined(LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 5000, debugDescription: ""))))
        #expect(!LanguageModelFactory.isDeclined(LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: .japanese, debugDescription: ""))))
        #expect(!LanguageModelFactory.isDeclined(CancellationError()))
        #expect(!LanguageModelFactory.isDeclined(CardMetadataService.Failure.tooShort))
    }
    #endif

    @Test("reads a JSON reply, fenced or not, and a fenced two-line reply")
    func readsJSONReply() {
        let expected = CardMetadata(title: "Riunione fornitori", summary: "Distinta base e ordini al magazzino per i sensori.")
        let plain = #"{"title": "Riunione fornitori", "summary": "Distinta base e ordini al magazzino per i sensori."}"#
        #expect(CardMetadataService.parse(plain) == expected)
        #expect(CardMetadataService.parse("```json\n{\n  \"Title\": \"Riunione fornitori\",\n  \"Summary\": \"Distinta base e ordini al magazzino per i sensori.\"\n}\n```") == expected)
        #expect(CardMetadataService.parse("```\nRiunione fornitori\nDistinta base e ordini al magazzino per i sensori.\n```") == expected)
    }

    @Test("a reply with stray braces and fences keeps its words, and one that is only code stores nothing")
    func stripsCodeFromBrokenReplies() {
        let broken = CardMetadataService.parse("Gratitude\nThe recording is about expressing gratitude.}}```json: {")
        #expect(broken == CardMetadata(title: "Gratitude", summary: "The recording is about expressing gratitude."))
        #expect(CardMetadata.sanitizedSummary("The recording is about expressing gratitude.}}```json: {") == "The recording is about expressing gratitude.")
        #expect(CardMetadataService.parse("}}```json: {") == CardMetadata(title: "", summary: ""))
        #expect(CardMetadataService.parse(#"{"title": "Riunione", "summ"#) == CardMetadata(title: "", summary: ""))
    }

    @Test("textInstructions folds in custom title and summary overrides, and falls back to the defaults when absent")
    func textInstructionsUsesOverrides() {
        let custom = CardMetadataService.textInstructions(
            CardMetadataPrompts(title: "a title mentioning the client's name", summary: "a summary noting the next steps")
        )
        #expect(custom.contains("a title mentioning the client's name"))
        #expect(custom.contains("a summary noting the next steps"))

        let defaultInstructions = CardMetadataService.textInstructions(CardMetadataPrompts())
        #expect(defaultInstructions.contains("3 to 6 words"))
        #expect(defaultInstructions.contains("140 characters"))
    }

    private struct StubModel: ParolaCore.LanguageModel {
        let reply: String
        let seen: Seen

        final class Seen: Sendable {
            private let values = OSAllocatedUnfairLock(initialState: [String]())
            func record(_ value: String) { values.withLock { $0.append(value) } }
            var all: [String] { values.withLock { $0 } }
        }

        func respond(history: [ChatTurn]) async throws -> String {
            seen.record(history.last?.text ?? "")
            return reply
        }
    }

    @Test("a model handed in writes the card from its two-line reply, and fresh wording steers away from the old title")
    func writesFromTheTaskModel() async throws {
        let seen = StubModel.Seen()
        let instructions = StubModel.Seen()
        let text = "Buongiorno, oggi parliamo della distinta base e degli ordini al magazzino per i sensori."
        let meta = try await CardMetadataService.generate(
            for: transcript(text),
            freshWording: true,
            previousTitle: "Riunione fornitori",
            makeModel: { given in
                instructions.record(given ?? "")
                return StubModel(reply: "Ordini sensori\nDistinta base e ordini.\n", seen: seen)
            }
        )
        #expect(meta == CardMetadata(title: "Ordini sensori", summary: "Distinta base e ordini."))
        #expect(seen.all == [text])
        #expect(instructions.all.first?.contains("Riunione fornitori") == true)

        _ = try await CardMetadataService.generate(
            for: transcript(text),
            previousTitle: "Riunione fornitori",
            makeModel: { given in
                instructions.record(given ?? "")
                return StubModel(reply: "A\nB", seen: seen)
            }
        )
        #expect(instructions.all.last?.contains("Riunione fornitori") == false)
    }
}
