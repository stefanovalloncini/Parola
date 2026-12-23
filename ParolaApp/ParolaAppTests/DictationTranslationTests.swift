import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

private struct SayingRecorder: DictationRecorder {
    let words: String
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { words }
}

/// Knows one line; anything else doesn't come back.
private struct OneLineTranslator: TranscriptTranslating {
    let line: String, translated: String
    var providerName: String { "mock" }

    func translate(_ texts: [(id: Int, text: String)], from source: String?, to target: String) async throws -> [Int: String] {
        Dictionary(uniqueKeysWithValues: texts.filter { $0.text == line }.map { ($0.id, translated) })
    }
}

@MainActor
@Suite("Dictate and translate, from the key to the app", .serialized)
struct DictationTranslationFlowTests {
    private func makeModel(hearing words: String, typed: CapturedInsertionStore) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("dictate-translate"))
        model.secureInputIsOn = { false }
        model.settings.dictationHistoryEnabled = true
        model.settings.selectedLanguage = "it"
        model.settings.dictationTranslateTarget = "en"
        let controller = model.dictationController
        controller.speak = { _, _ in }
        controller.targetReader = { _ in DictationTarget(processID: 1, bundleID: "com.example.Editor", appName: "Editor") }
        controller.recorderFactory = { _ in SayingRecorder(words: words) }
        controller.inserterFactory = { CapturingTextInserter(store: typed) }
        return model
    }

    private func take(_ model: AppModel) async {
        let controller = model.dictationController
        model.startDictationFromIntent(.translation)
        await waitUntil { controller.state == .listening }
        #expect(controller.takeTranslatesInto == SupportedLanguages.displayName(for: "en"))
        model.stopDictationFromIntent()
        await waitUntil { controller.state == .idle && !model.dictationHistory.records.isEmpty }
    }

    @Test("the text goes in translated and History keeps both; without the languages the words go in once as spoken, with why", .timeLimit(.minutes(1)))
    func bothTextsAreKept() async throws {
        let said = "ci vediamo domani alle tre"
        let typed = CapturedInsertionStore()
        let model = makeModel(hearing: said, typed: typed)
        model.translationCoordinator.translatorOverride = OneLineTranslator(line: said, translated: "See you tomorrow at three")
        await take(model)
        #expect(typed.all() == ["See you tomorrow at three"])
        let record = try #require(model.dictationHistory.records.first)
        #expect(record.rawText == said)
        #expect(record.finalText == "See you tomorrow at three")
        #expect(record.translatedInto == "en")
        model.abortDictation()

        let lacking = makeModel(hearing: said, typed: typed)
        typed.clear()
        lacking.dictationController.translation.pairStatus = { _ in .needsDownload }
        await take(lacking)
        #expect(typed.all() == [said])
        let failure = DictationCleanupFailure.notTranslated(.languagesMissing(source: "it", target: "en"))
        #expect(lacking.dictationHistory.records.first?.cleanupFailure == failure)
        #expect(lacking.dictationController.translation.missing == .init(source: "it", target: "en"))
        lacking.abortDictation()
    }

    @Test("History keeps what went in, without the send word", .timeLimit(.minutes(1)))
    func sendWordStaysOutOfHistory() async {
        let typed = CapturedInsertionStore()
        let model = makeModel(hearing: "ci vediamo domani, invia", typed: typed)
        let controller = model.dictationController
        controller.inserterFactory = {
            var inserter = TargetedTextInserter(base: CapturingTextInserter(store: typed), target: nil)
            inserter.send = DictationSend(endWordSends: true)
            inserter.sleep = { _ in }
            inserter.pressReturn = {}
            return inserter
        }
        model.startDictationFromIntent()
        await waitUntil { controller.state == .listening }
        model.stopDictationFromIntent()
        await waitUntil { controller.state == .idle && !model.dictationHistory.records.isEmpty }
        #expect(typed.all() == ["ci vediamo domani"])
        #expect(model.dictationHistory.records.first?.finalText == "ci vediamo domani")
        model.abortDictation()
    }

    @Test("Return follows the send word that was said, never one the translation ends in", arguments: [
        ("dimmi cosa devo mandare", "Tell me what to send", "Tell me what to send", false),
        ("ci vediamo domani. Invia.", "See you tomorrow.", "See you tomorrow.", true),
    ])
    func sendWord(said: String, translated: String, goesIn: String, sends: Bool) async throws {
        let model = makeModel(hearing: said, typed: CapturedInsertionStore())
        model.settings.dictationEndWordSends = true
        let line = sends ? "ci vediamo domani." : said
        model.translationCoordinator.translatorOverride = OneLineTranslator(line: line, translated: translated)
        let binding = try #require(model.dictationPipelineConfiguration(translatingInto: "en").bind?(nil))
        let typed = CapturedInsertionStore()
        let returns = OSAllocatedUnfairLock(initialState: 0)
        let made = try #require(binding.inserter as? TargetedTextInserter)
        var inserter = TargetedTextInserter(base: CapturingTextInserter(store: typed), target: nil)
        inserter.send = made.send
        inserter.spokenSend = made.spokenSend
        inserter.sleep = { _ in }
        inserter.pressReturn = { returns.withLock { $0 += 1 } }

        let processed = await binding.postProcessor.processReporting(said)
        #expect(processed.cleanupFailure == nil)
        try await inserter.insert(processed.textToInsert)
        #expect(typed.all() == [goesIn])
        #expect(returns.withLock { $0 } == (sends ? 1 : 0))
    }
}
