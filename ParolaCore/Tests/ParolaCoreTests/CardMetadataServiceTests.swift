import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Card metadata service", .serialized)
struct CardMetadataServiceTests {
    private func transcript(_ text: String) -> Transcript {
        Transcript(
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

    private struct StubModel: LanguageModel {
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
