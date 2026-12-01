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
        #expect(DictationCleanupFailure.serviceFailed(service: "Groq").note(bundle: italian) == "Non pulito: Groq ha rifiutato o non ha risposto")
        let reasons: [DictationCleanupFailure] = [.timedOut, .modelUnavailable, .serviceFailed(service: nil), .emptyReply]
        let notes = Set(reasons.map { $0.note() })
        #expect(notes.count == reasons.count)
    }
}
