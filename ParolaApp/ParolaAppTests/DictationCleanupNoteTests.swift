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
            model.settings.dictationCleanupPromptID = cleanup.id.uuidString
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
            .timedOut, .modelUnavailable, .fallbackUnavailable, .modelStopped, .serviceFailed(service: nil), .emptyReply, .snippetNotKept,
            .factsNotKept, .replyCutOff, .unknown, .notTranslated(.languagesMissing(source: "it", target: "en")),
            .notTranslated(.unsupported(source: "it", target: "en")), .notTranslated(.timedOut), .notTranslated(.incomplete), .notTranslated(.numbersNotKept),
            .notTranslated(.replyCutOff), .notTranslated(.serviceFailed(service: nil)),
        ]
        let notes = Set(reasons.map { $0.note() })
        #expect(notes.count == reasons.count)
    }

    @Test("a History row shows the note and offers Clean Up Again; a cleaned row offers neither")
    func rowOffersCleanUpAgain() {
        var ran = false
        let actions = DictationHistoryRowActions(
            copy: {}, copyOriginal: {}, insertAgain: {}, transcribeAgain: {}, cleanUpAgain: { ran = true },
            saveToLibrary: {}, showInLibrary: {}, playAudio: {}, exportAudio: {}, delete: {}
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

    private func report(_ text: String, failure: DictationCleanupFailure?) -> DictationTakeReport {
        DictationTakeReport(
            endedAt: Date(), duration: 1, target: nil, rawText: text, finalText: text, outcome: .inserted,
            details: DictationTakeDetails(), cleanupFailure: failure
        )
    }

    @Test("an uncleaned take's note shows once, and the next clean take shows plain Inserted")
    func noteDoesNotCarryToTheNextTake() {
        let controller = DictationController()
        let generation = controller.coordinatorGeneration
        controller.takeFinished(report("one", failure: .emptyReply))
        controller.handleStateChange(.transcribing, generation: generation)
        controller.handleStateChange(.idle, generation: generation)
        #expect(controller.beat == .insertedUncleaned(note: DictationCleanupFailure.emptyReply.note(), record: nil))

        controller.handleStateChange(.listening, generation: generation)
        #expect(controller.beat == nil)
        controller.handleStateChange(.transcribing, generation: generation)
        controller.takeFinished(report("two", failure: nil))
        controller.handleStateChange(.idle, generation: generation)
        #expect(controller.beat == .inserted)
        #expect(controller.lastCleanupFailure == nil)
        controller.stop()
    }

    private func sentinelOnPasteboard() -> String {
        let sentinel = "kept-\(UUID().uuidString)"
        let board = NSPasteboard(name: NSPasteboard.Name("app.parola.test.dictationHistory"))
        board.clearContents()
        board.setString(sentinel, forType: .string)
        return sentinel
    }

    private func seeded(_ model: AppModel, _ record: DictationRecord) async {
        await model.dictationHistory.settle()
        model.dictationHistory.seed([record])
        await model.dictationHistory.settle()
    }

    @Test("Clean Up Again puts the cleaned text in the row and clears the note, without copying or inserting")
    func cleanUpAgainSucceeds() async throws {
        try await withMocks([.foundation: MockLanguageModelResponse(text: "Hello there, cleaned again.")]) {
            let model = makeModel()
            let record = uncleanedRecord()
            await seeded(model, record)
            let sentinel = sentinelOnPasteboard()

            let done = await model.cleanUpDictationAgain(record.id)

            #expect(done)
            let after = model.dictationHistory.record(id: record.id)
            #expect(after?.finalText == "Hello there, cleaned again.")
            #expect(after?.rawText == "hello there")
            #expect(after?.cleanupFailure == nil)
            #expect(pastedText == sentinel)
            #expect(!CapturedInsertionStore.shared.all().contains("Hello there, cleaned again."))
        }
    }

    @Test("with no cleanup style for the app now, Clean Up Again leaves the row and says so")
    func cleanUpAgainWithoutAStyle() async throws {
        try await withMocks([.foundation: MockLanguageModelResponse(text: "unused")]) {
            let model = makeModel()
            model.settings.dictationCleanupPromptID = ""
            let record = uncleanedRecord()
            await seeded(model, record)
            let sentinel = sentinelOnPasteboard()

            let done = await model.cleanUpDictationAgain(record.id)

            #expect(!done)
            #expect(model.dictationHistory.record(id: record.id) == record)
            #expect(model.dictationHistory.notices[record.id] == String(localized: "No cleanup style for this app now"))
            #expect(pastedText == sentinel)
        }
    }

    @Test("Clean Up Again that fails again keeps the text and names the service without quoting it")
    func cleanUpAgainFailsAgain() async throws {
        let refused = MockLanguageModelResponse(failure: MockLanguageModelFailure(code: .missingAPIKey, message: "secret detail"))
        try await withMocks([.openAI: refused]) {
            let model = makeModel()
            let service = AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini")
            model.acknowledgeRemoteAI()
            model.setAIServices(model.aiServices + [service])
            model.setLanguageModel(service.choice, for: .dictationCleanup)
            let record = uncleanedRecord(.timedOut)
            await seeded(model, record)

            let done = await model.cleanUpDictationAgain(record.id)

            #expect(!done)
            let after = model.dictationHistory.record(id: record.id)
            #expect(after?.finalText == "Hello there")
            #expect(after?.cleanupFailure == .serviceFailed(service: "Work OpenAI"))
            #expect(after?.cleanupFailure?.note() == "Not cleaned up: Work OpenAI refused or didn't answer")
            #expect(!CapturedInsertionStore.shared.all().contains("Hello there"))
        }
    }

    @Test("a cloud pick that fell back to the device, and a device model that stopped, each say what ran")
    func failuresNameWhatRan() {
        let model = makeModel()
        #expect(model.dictationCleanupFailure(building: true) == .modelUnavailable)
        #expect(model.dictationCleanupFailure(building: false) == .modelStopped)
        let service = AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini")
        model.setAIServices(model.aiServices + [service])
        model.setLanguageModel(service.choice, for: .dictationCleanup)
        #expect(model.dictationCleanupFailure(building: true) == .fallbackUnavailable, "the remote notice isn't accepted, so the device stood in")
        model.acknowledgeRemoteAI()
        #expect(model.dictationCleanupFailure(building: false) == .serviceFailed(service: "Work OpenAI"))
    }

    private let slow = MockLanguageModelResponse(text: "Cleaned late.", delayMs: 400)

    @Test("a row deleted while Clean Up Again runs stays deleted and leaves no Undo step", .timeLimit(.minutes(1)))
    func deletedMeanwhile() async throws {
        try await withMocks([.foundation: slow]) {
            let model = makeModel()
            let undo = UndoManager()
            undo.groupsByEvent = false
            model.undoManager = undo
            let record = uncleanedRecord()
            await seeded(model, record)

            let running = Task { await model.cleanUpDictationAgain(record.id) }
            let started = await waitUntil { model.dictationHistory.transcribing.contains(record.id) }
            #expect(started)
            model.deleteDictations([record.id])
            let done = await running.value

            #expect(!done)
            #expect(model.dictationHistory.record(id: record.id) == nil)
            #expect(undo.undoActionName == String(localized: "Delete Dictation"))
        }
    }

    @Test("a row Transcribe Again rewrote meanwhile keeps the new text, and a second click while it runs does nothing", .timeLimit(.minutes(1)))
    func rewrittenMeanwhile() async throws {
        try await withMocks([.foundation: slow]) {
            let model = makeModel()
            let undo = UndoManager()
            undo.groupsByEvent = false
            model.undoManager = undo
            let record = uncleanedRecord()
            await seeded(model, record)

            let running = Task { await model.cleanUpDictationAgain(record.id) }
            let started = await waitUntil { model.dictationHistory.transcribing.contains(record.id) }
            #expect(started)
            let second = await model.cleanUpDictationAgain(record.id)
            #expect(!second)
            #expect(model.dictationHistory.transcribing.contains(record.id), "the second click left the first one's spinner up")
            model.dictationHistory.change(record.id) {
                $0.rawText = "new words"
                $0.finalText = "New words."
                $0.cleanupFailure = nil
            }
            let done = await running.value

            #expect(!done)
            let after = model.dictationHistory.record(id: record.id)
            #expect(after?.finalText == "New words.")
            #expect(after?.cleanupFailure == nil)
            #expect(!undo.canUndo)
        }
    }
}

extension TranscriberMockSuites {
    @MainActor
    @Suite("Dictation Transcribe Again note", .serialized)
    struct DictationTranscribeAgainNoteTests {
        @Test("Transcribe Again refreshes the note, and Undo brings it back", .timeLimit(.minutes(1)))
        func transcribeAgainRefreshesTheNote() async throws {
            try await withMocksCleared([.transcriber]) {
                await MockTranscriberRegistry.shared.install(
                    engineID: nil, response: MockTranscriberResponse(segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "hello again")])
                )
                try await MockLanguageModelStore.shared.withLease { @MainActor in
                    await MockLanguageModelStore.shared.clear()
                    await MockLanguageModelStore.shared.install(provider: .foundation, response: MockLanguageModelResponse(text: "Hello again."))
                    do {
                        let model = makeRecordingModel("transcribe-again-note")
                        if let cleanup = Prompt.builtIns.first(where: { $0.name == "Cleanup" }) {
                            model.settings.dictationCleanupPromptID = cleanup.id.uuidString
                        }
                        let undo = UndoManager()
                        undo.groupsByEvent = false
                        model.undoManager = undo
                        let store = try #require(model.dictationHistory.store)
                        let audioFolder = await store.folder.appendingPathComponent("audio", isDirectory: true)
                        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
                        let wav = try makeTakeWAV("again", in: audioFolder)
                        let record = DictationRecord(
                            date: Date(), duration: 1, bundleID: "com.example.Notes", appName: "Notes", rawText: "hello there",
                            finalText: "Hello there", outcome: .inserted, audioFileName: wav.lastPathComponent, cleanupFailure: .timedOut
                        )
                        await model.dictationHistory.settle()
                        model.dictationHistory.seed([record])
                        await model.dictationHistory.settle()

                        let done = await model.transcribeDictationAgain(record.id)

                        #expect(done)
                        let after = model.dictationHistory.record(id: record.id)
                        #expect(after?.rawText == "hello again")
                        #expect(after?.finalText == "Hello again.")
                        #expect(after?.cleanupFailure == nil)
                        undo.undo()
                        let restored = model.dictationHistory.record(id: record.id)
                        #expect(restored?.finalText == "Hello there")
                        #expect(restored?.cleanupFailure == .timedOut)
                    } catch {
                        await MockLanguageModelStore.shared.clear()
                        throw error
                    }
                    await MockLanguageModelStore.shared.clear()
                }
            }
        }
    }
}
