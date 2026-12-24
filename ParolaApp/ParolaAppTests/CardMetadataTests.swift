import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

private final class RunCounter: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: 0)

    func bump() { state.withLock { $0 += 1 } }
    var count: Int { state.withLock { $0 } }
}

@MainActor
@Suite("Card metadata generation", .serialized)
struct CardMetadataTests {
    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("cardmetadata"))
    }

    @Test("defaults: generation and both display toggles are on")
    func defaultsOn() {
        let model = makeModel(temporaryDefaults())
        #expect(model.settings.generatesCardMetadata)
        #expect(model.settings.showAITitles == .unlessNamed)
        #expect(model.settings.showAISummaries)
    }

    private func withOnDeviceMock<T: Sendable>(
        _ text: String,
        _ body: @MainActor () async throws -> T
    ) async rethrows -> T {
        try await withMocks([.foundation: text], body)
    }

    /// Takes the store's lease, installs the mocks, runs the body and clears them whether the body
    /// returns or throws. The store is process-global while swift-testing runs suites in parallel.
    private func withMocks<T: Sendable>(
        _ responses: [MockLanguageModelStore.Provider: String],
        _ body: @MainActor () async throws -> T
    ) async rethrows -> T {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            for (provider, text) in responses {
                await MockLanguageModelStore.shared.install(
                    provider: provider,
                    response: MockLanguageModelResponse(text: text)
                )
            }
            do {
                let value = try await body()
                await MockLanguageModelStore.shared.clear()
                return value
            } catch {
                await MockLanguageModelStore.shared.clear()
                throw error
            }
        }
    }

    @Test("a finished transcript gets an AI title and summary from the mock model")
    func generatesOnCompletion() async throws {
        try await withOnDeviceMock("Piano vendite\nRiepilogo delle quote per canale.") {
            let model = makeModel(temporaryDefaults())
            let entry = try await model.library.add(transcript: longTranscript(), audioSource: nil, category: .transcription, source: .file)
            await model.generateCardMetadata(for: entry.id, transcript: longTranscript())
            let reloaded = try #require(model.libraryEntry(id: entry.id))
            #expect(reloaded.aiTitle == "Piano vendite")
            #expect(reloaded.shortSummary == "Riepilogo delle quote per canale.")
        }
    }

    @Test("a service picked for titles writes the card; until the notice is accepted the card stays on device")
    func serviceWritesTheCard() async throws {
        try await withMocks([.foundation: "Titolo locale\nRiepilogo locale.", .openAI: "Titolo remoto\nRiepilogo remoto."]) {
            let model = makeModel(temporaryDefaults())
            let service = AIServiceConfig(kind: .openAI, name: "OpenAI", model: "gpt-4o-mini")
            model.setAIServices([service])
            model.setLanguageModel(service.choice, for: .cardMetadata)
            let entry = try await model.library.add(transcript: longTranscript(), audioSource: nil, category: .transcription, source: .file)

            await model.generateCardMetadata(for: entry.id, transcript: longTranscript())
            #expect(model.libraryEntry(id: entry.id)?.aiTitle == "Titolo locale")

            model.acknowledgeRemoteAI()
            await model.generateCardMetadata(for: entry.id, transcript: longTranscript())
            #expect(model.libraryEntry(id: entry.id)?.aiTitle == "Titolo remoto")
            #expect(model.libraryEntry(id: entry.id)?.shortSummary == "Riepilogo remoto.")
        }
    }

    @Test("a card lands on its row without listing the library again")
    func cardPatchesTheRow() async throws {
        let model = makeModel(temporaryDefaults())
        await model.libraryRefreshTask?.value
        model.cardMetadataOperation = { _ in CardMetadata(title: "Piano vendite", summary: "Quote per canale.") }
        let entry = try await model.library.add(transcript: longTranscript(), audioSource: nil, category: .transcription, source: .file)
        model.landLibraryEntry(entry)
        let refreshes = model.libraryRefreshes

        await model.generateCardMetadata(for: entry.id, transcript: longTranscript())

        #expect(model.libraryEntry(id: entry.id)?.aiTitle == "Piano vendite")
        #expect(model.libraryEntry(id: entry.id)?.shortSummary == "Quote per canale.")
        #expect(model.libraryRefreshes == refreshes)
    }

    @Test("generation is skipped when the toggle is off")
    func skippedWhenOff() async throws {
        try await withOnDeviceMock("T\nS") {
            let model = makeModel(temporaryDefaults())
            model.settings.generatesCardMetadata = false
            let entry = try await model.library.add(transcript: longTranscript(), audioSource: nil, category: .transcription, source: .file)
            await model.generateCardMetadata(for: entry.id, transcript: longTranscript())
            let stored = try await model.library.load(entry.id)
            #expect(stored.entry.aiTitle == nil)
            #expect(stored.entry.shortSummary == nil)
        }
    }

    @Test("regenerateCardMetadata bypasses the generation toggle")
    func regenerateBypassesToggle() async throws {
        try await withOnDeviceMock("Piano vendite\nRiepilogo delle quote per canale.") {
            let model = makeModel(temporaryDefaults())
            model.settings.generatesCardMetadata = false
            let entry = try await model.library.add(transcript: longTranscript(), audioSource: nil, category: .transcription, source: .file)
            model.selectedEntryID = entry.id
            model.transcript = longTranscript()

            model.regenerateCardMetadata()
            var written = false
            for _ in 0..<3_000 {
                if try await model.library.load(entry.id).entry.aiTitle != nil { written = true; break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(written)
            let reloaded = try await model.library.load(entry.id).entry
            #expect(reloaded.aiTitle == "Piano vendite")
            #expect(reloaded.shortSummary == "Riepilogo delle quote per canale.")
        }
    }

    private func selectNewEntry(_ model: AppModel, transcript: Transcript) async throws -> LibraryEntry {
        await model.libraryRefreshTask?.value
        let entry = try await model.library.add(transcript: transcript, audioSource: nil, category: .transcription, source: .file)
        model.landLibraryEntry(entry)
        model.selectedEntryID = entry.id
        model.transcript = transcript
        return entry
    }

    @Test("a press while the title and summary are being written starts nothing, and the entry is free again afterwards")
    func pressDuringARunStartsNothing() async throws {
        let model = makeModel(temporaryDefaults())
        let entry = try await selectNewEntry(model, transcript: longTranscript())
        let started = RunCounter()
        let (release, releaser) = AsyncStream<Void>.makeStream()
        model.cardMetadataOperation = { _ in
            started.bump()
            for await _ in release { break }
            return CardMetadata(title: "Piano vendite", summary: "Quote per canale.")
        }

        model.regenerateCardMetadata()
        await waitUntil { started.count == 1 }
        #expect(model.isWritingCardMetadata)
        model.regenerateCardMetadata()
        await settle()
        #expect(started.count == 1)

        releaser.yield()
        releaser.finish()
        await waitUntil { !model.isWritingCardMetadata }
        #expect(started.count == 1)
        #expect(model.libraryEntry(id: entry.id)?.aiTitle == "Piano vendite")
    }

    @Test("a press that fails says so under the button and keeps the old title and summary, and the next press replaces the line")
    func failedPressKeepsTheOldCard() async throws {
        let model = makeModel(temporaryDefaults())
        let entry = try await selectNewEntry(model, transcript: longTranscript())
        model.landLibraryEntry(try await model.library.setCardMetadata(aiTitle: "Old title", shortSummary: "Old summary.", for: entry.id))
        model.cardMetadataOperation = { _ in nil }

        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen != nil }
        #expect(!model.isWritingCardMetadata)
        #expect(model.cardMetadataNoteOnScreen?.tone == .problem)
        let kept = try await model.library.load(entry.id).entry
        #expect(kept.aiTitle == "Old title")
        #expect(kept.shortSummary == "Old summary.")

        model.cardMetadataOperation = { _ in CardMetadata(title: "New title", summary: "New summary.") }
        model.regenerateCardMetadata()
        await waitUntil { model.libraryEntry(id: entry.id)?.aiTitle == "New title" && !model.isWritingCardMetadata }
        #expect(model.cardMetadataNoteOnScreen?.tone == .info)
        #expect(model.libraryEntry(id: entry.id)?.shortSummary == "New summary.")
    }

    @Test("the line under the button goes when another transcript opens")
    func noteGoesWhenAnotherTranscriptOpens() async throws {
        let model = makeModel(temporaryDefaults())
        _ = try await selectNewEntry(model, transcript: longTranscript())
        model.cardMetadataOperation = { _ in nil }

        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen != nil }
        model.installStoredTranscript(longTranscript())

        #expect(model.cardMetadataNote == nil)
    }

    @Test("why a card wrote nothing stays under the button after the press's line goes, until a run writes one")
    func failureReasonStaysUntilACardIsWritten() async throws {
        let model = makeModel(temporaryDefaults())
        let entry = try await selectNewEntry(model, transcript: longTranscript())
        model.cardMetadataOperation = { _ in nil }

        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen != nil && !model.isWritingCardMetadata }
        model.installStoredTranscript(longTranscript())
        #expect(model.cardMetadataNoteOnScreen == nil)
        #expect(model.cardFailureOnScreen == String(localized: "Couldn't write a title and summary. Try again."))

        model.cardMetadataOperation = { _ in CardMetadata(title: "Piano vendite", summary: "Quote per canale.") }
        model.regenerateCardMetadata()
        await waitUntil { model.libraryEntry(id: entry.id)?.aiTitle == "Piano vendite" && !model.isWritingCardMetadata }
        #expect(model.cardFailureOnScreen == nil)
    }

    @Test("a press that comes back with the same title and summary says so")
    func repeatedCardSaysSo() async throws {
        let model = makeModel(temporaryDefaults())
        let entry = try await selectNewEntry(model, transcript: longTranscript())
        model.cardMetadataOperation = { _ in CardMetadata(title: "Piano vendite", summary: "Quote per canale.") }

        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen != nil && !model.isWritingCardMetadata }
        let first = model.cardMetadataNoteOnScreen?.text
        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen?.text != first && !model.isWritingCardMetadata }

        #expect(model.cardMetadataNoteOnScreen?.text == String(localized: "Same title and summary as before."))
        #expect(model.libraryEntry(id: entry.id)?.aiTitle == "Piano vendite")
    }

    @Test("a transcript too short for a title says so and writes nothing")
    func shortTranscriptSaysSo() async throws {
        let model = makeModel(temporaryDefaults())
        let short = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Ciao.")],
            language: "it", modelName: "m", sourceURL: URL(fileURLWithPath: "/tmp/a.wav")
        )
        let entry = try await selectNewEntry(model, transcript: short)

        model.regenerateCardMetadata()
        await waitUntil { model.cardMetadataNoteOnScreen != nil }

        #expect(model.cardMetadataNoteOnScreen?.tone == .info)
        #expect(!model.isWritingCardMetadata)
        #expect(try await model.library.load(entry.id).entry.aiTitle == nil)
    }

    @Test("toggling AI titles bumps the library version so rows redraw")
    func toggleBumpsVersion() {
        let model = makeModel(temporaryDefaults())
        let before = model.libraryVersion
        model.settings.showAITitles = .never
        #expect(model.libraryVersion == before + 1)
    }

    @Test("blank custom prompts trim to nil so the built-in instructions are used")
    func resolvedPromptTrimsBlankToNil() {
        #expect(AppModel.resolvedPrompt("") == nil)
        #expect(AppModel.resolvedPrompt("   \n\t ") == nil)
        #expect(AppModel.resolvedPrompt("  Mention the client's name.  ") == "  Mention the client's name.  ")
    }

    private func longTranscript() -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 9, text: String(repeating: "vendite per canale ", count: 6))],
            language: "it", modelName: "m", sourceURL: URL(fileURLWithPath: "/tmp/a.wav")
        )
    }
}
