import AppKit
import Foundation
import ParolaCore
import ParolaDictation
import SwiftUI
import Testing
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Dictation clean-up note", .serialized)
struct DictationCleanupNoteTests {
    private func makeModel() -> AppModel {
        let bootstrap = AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("cleanup-note"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: SystemFilePicker(),
            enabledFeaturesOverride: Set(ParolaFeature.allCases),
            apiKeyStore: InMemoryAPIKeyStore(keys: [.openAI: "sk-test"])
        )
        let model = AppModel(bootstrap: bootstrap)
        if let cleanup = Prompt.builtIns.first(where: { $0.name == "Cleanup" }) {
            model.dictationCleanupPromptID = cleanup.id.uuidString
        }
        return model
    }

    private func withMocks<T: Sendable>(
        _ responses: [MockLanguageModelStore.Provider: MockLanguageModelResponse],
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        try await MockLanguageModelStore.shared.withLease {
            await MockLanguageModelStore.shared.clear()
            for (provider, response) in responses {
                await MockLanguageModelStore.shared.install(provider: provider, response: response)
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

    private func uncleanedRecord(_ failure: DictationCleanupFailure = .timedOut) -> DictationRecord {
        DictationRecord(
            date: Date(), duration: 3, bundleID: "com.example.Notes", appName: "Notes", rawText: "hello there",
            finalText: "Hello there", outcome: .inserted, cleanupFailure: failure
        )
    }

    private var pastedText: String? {
        NSPasteboard(name: NSPasteboard.Name("app.parola.test.dictationHistory")).string(forType: .string)
    }

    @Test("the HUD's inserted state says why a take went in as spoken, and says nothing more for a cleaned take")
    func hudShowsTheNote() {
        let id = UUID()
        let note = DictationCleanupFailure.timedOut.note()
        #expect(DictationBeat(.inserted, cleanupFailure: .timedOut, record: id) == .insertedUncleaned(note: note, record: id))
        #expect(DictationBeat(.inserted, cleanupFailure: nil, record: id) == .inserted)

        let uncleaned = HostedWindow(DictationHUDFace(style: .overlay, phase: .insertedUncleaned(note)), width: 380, height: 84)
        let uncleanedWords = HostedAccessibility.words(in: uncleaned.host)
        uncleaned.close()
        #expect(uncleanedWords.contains(note))

        let cleaned = HostedWindow(DictationHUDFace(style: .overlay, phase: .inserted), width: 268, height: 64)
        let cleanedWords = HostedAccessibility.words(in: cleaned.host)
        cleaned.close()
        #expect(cleanedWords.contains(String(localized: "Inserted")))
        #expect(!cleanedWords.contains(note))
    }

    @Test("each reason reads as its own line, naming the service and never quoting it")
    func notesNameTheService() throws {
        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(DictationCleanupFailure.serviceFailed(service: "Groq").note() == "Not cleaned up: Groq refused or didn't answer")
        #expect(DictationCleanupFailure.serviceFailed(service: "Groq").note(bundle: italian) == "Senza pulizia: Groq ha rifiutato o non ha risposto")
        let reasons: [DictationCleanupFailure] = [
            .timedOut, .modelUnavailable, .fallbackUnavailable, .modelStopped, .serviceFailed(service: nil), .emptyReply, .unknown,
        ]
        let notes = Set(reasons.map { $0.note() })
        #expect(notes.count == reasons.count)
    }

    @Test("a History row shows the note and offers Clean Up Again; a cleaned row offers neither")
    func rowOffersCleanUpAgain() {
        var ran = false
        let actions = DictationHistoryRowActions(
            copy: {}, copyOriginal: {}, insertAgain: {}, transcribeAgain: {}, cleanUpAgain: { ran = true },
            saveToLibrary: {}, showInLibrary: {}, delete: {}
        )
        let note = DictationCleanupFailure.serviceFailed(service: "OpenAI").note()
        let row = DictationHistoryRow(
            record: uncleanedRecord(.serviceFailed(service: "OpenAI")), isSelected: false, isExpanded: false, hasAudio: false,
            isTranscribing: false, canInsert: false, now: Date(), actions: actions
        )
        let hosted = HostedWindow(row, width: 700, height: 120)
        let element = HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Delete") }
        #expect(element?.label?.contains(note) == true)
        #expect(element?.actions.contains("Clean Up Again") == true)
        if let element { HostedAccessibility.perform("Clean Up Again", on: element) }
        hosted.close()
        #expect(ran)

        var cleanedRecord = uncleanedRecord()
        cleanedRecord.cleanupFailure = nil
        let cleanedRow = DictationHistoryRow(
            record: cleanedRecord, isSelected: false, isExpanded: false, hasAudio: false, isTranscribing: false,
            canInsert: false, now: Date(), actions: actions
        )
        let cleanedHosted = HostedWindow(cleanedRow, width: 700, height: 120)
        let cleanedElement = HostedAccessibility.elements(in: cleanedHosted.host).first { $0.actions.contains("Delete") }
        cleanedHosted.close()
        #expect(cleanedElement?.actions.contains("Clean Up Again") == false)
        #expect(cleanedElement?.label?.contains(note) == false)
    }

    @Test("Clean Up Again puts the cleaned text in the row, clears the note and copies it, and inserts nothing")
    func cleanUpAgainSucceeds() async throws {
        try await withMocks([.foundation: MockLanguageModelResponse(text: "Hello there, cleaned again.")]) {
            let model = makeModel()
            let record = uncleanedRecord()
            await model.dictationHistory.settle()
            model.dictationHistory.seed([record])
            await model.dictationHistory.settle()

            let done = await model.cleanUpDictationAgain(record.id)

            #expect(done)
            let after = model.dictationHistory.record(id: record.id)
            #expect(after?.finalText == "Hello there, cleaned again.")
            #expect(after?.rawText == "hello there")
            #expect(after?.cleanupFailure == nil)
            #expect(pastedText == "Hello there, cleaned again.")
            #expect(!CapturedInsertionStore.shared.all().contains("Hello there, cleaned again."))
        }
    }

    @Test("Clean Up Again that fails again keeps the text and updates the note with the new reason")
    func cleanUpAgainFailsAgain() async throws {
        let refused = MockLanguageModelResponse(failure: MockLanguageModelFailure(code: .modelError, message: "secret detail"))
        try await withMocks([.openAI: refused]) {
            let model = makeModel()
            let service = AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini")
            model.acknowledgeRemoteAI()
            model.setAIServices(model.aiServices + [service])
            model.setLanguageModel(service.choice, for: .dictationCleanup)
            let record = uncleanedRecord(.timedOut)
            await model.dictationHistory.settle()
            model.dictationHistory.seed([record])
            await model.dictationHistory.settle()

            let done = await model.cleanUpDictationAgain(record.id)

            #expect(!done)
            let after = model.dictationHistory.record(id: record.id)
            #expect(after?.finalText == "Hello there")
            #expect(after?.cleanupFailure == .serviceFailed(service: "Work OpenAI"))
            #expect(!CapturedInsertionStore.shared.all().contains("Hello there"))
        }
    }
}
