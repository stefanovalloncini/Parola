import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

private final class Log: Sendable {
    private let lines = OSAllocatedUnfairLock(initialState: [String]())
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

private struct FlakyTranslator: TranscriptTranslating {
    let failing: String
    let log: Log

    var providerName: String { "flaky" }

    func translate(_ texts: [(id: Int, text: String)], from source: String?, to target: String) async throws -> [Int: String] {
        guard let unit = texts.first else { return [:] }
        log.add(unit.text)
        if unit.text == failing { throw TranslationFailure.refused }
        return [unit.id: "[\(target)] \(unit.text)"]
    }

    enum TranslationFailure: Error { case refused }
}

@MainActor
@Suite("Caption translation")
struct CaptionTranslationTests {

    @Test("with Cohere picked, English captions follow the model that runs them: Whisper translates, Parakeet doesn't")
    func cohereCaptionsTranslateOnTheirStandIn() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("cohere-captions"))
        model.settings.selectedModel = "cohere_transcribe-2.0-nano"
        model.settings.liveCaptionsTranslateTarget = CaptionTranslateTarget.whisperEnglishSetting

        model.modelResidency.isInstalled = { ["cohere_transcribe-2.0-nano", "openai_whisper-large-v3_turbo"].contains($0) }
        #expect(model.liveTextModel == "openai_whisper-large-v3_turbo")
        #expect(model.effectiveLiveCaptionsTranslation == .whisperEnglish)

        model.modelResidency.isInstalled = { ["cohere_transcribe-2.0-nano"].contains($0) }
        #expect(model.liveTextModel == "apple-speech-analyzer")
        #expect(model.effectiveLiveCaptionsTranslation == .off)
    }

    @Test("lines come back in the order they were sent; a failure leaves its line and the next one still translates")
    func queueKeepsOrderAndSurvivesAFailure() async {
        let log = Log()
        let outcomes = OSAllocatedUnfairLock(initialState: [String]())
        let translator = CaptionLineTranslator(
            source: "it",
            target: "en",
            makeTranslator: { FlakyTranslator(failing: "due", log: log) },
            report: { outcome in
                switch outcome {
                case .translated(let line, let text): outcomes.withLock { $0.append("\(line.index)=\(text)") }
                case .failed(let line): outcomes.withLock { $0.append("\(line.index) failed") }
                case .unavailable: outcomes.withLock { $0.append("unavailable") }
                }
            }
        )
        translator.enqueue(index: 0, text: "uno")
        translator.enqueue(index: 1, text: "due")
        translator.enqueue(index: 2, text: "tre")
        await translator.finish()

        #expect(log.all == ["uno", "due", "tre"])
        #expect(outcomes.withLock { $0 } == ["0=[en] uno", "1 failed", "2=[en] tre"])
    }

    @Test("no translator for the pair reports it once and translates nothing")
    func unavailablePair() async {
        let outcomes = OSAllocatedUnfairLock(initialState: [String]())
        let translator = CaptionLineTranslator(
            source: "it",
            target: "es",
            makeTranslator: { nil },
            report: { outcome in
                if case .unavailable = outcome { outcomes.withLock { $0.append("unavailable") } }
            }
        )
        translator.enqueue(index: 0, text: "uno")
        await translator.finish()
        #expect(outcomes.withLock { $0 } == ["unavailable"])
    }

    private let offered = [
        CaptionTranslateLanguage(code: "es", installed: false),
        CaptionTranslateLanguage(code: "en", installed: true),
        CaptionTranslateLanguage(code: "it", installed: true),
        CaptionTranslateLanguage(code: "de", installed: true),
        CaptionTranslateLanguage(code: "fr", installed: false),
        CaptionTranslateLanguage(code: "ja", installed: true),
    ]

    @Test("the menu lists installed pairs first, leaves out the spoken language and English, and offers nothing without a source")
    func menuList() {
        let name: (String) -> String = { SupportedLanguages.displayName(for: $0) }
        let fromItalian = CaptionTranslateMenu.languages(from: "it", offered: offered, name: name)
        #expect(fromItalian.map(\.code) == ["de", "ja", "fr", "es"])
        #expect(fromItalian.map(\.installed) == [true, true, false, false])

        #expect(CaptionTranslateMenu.languages(from: "it-IT", offered: offered, name: name).map(\.code) == ["de", "ja", "fr", "es"])
        #expect(CaptionTranslateMenu.languages(from: nil, offered: offered, name: name).isEmpty)
        #expect(CaptionTranslateMenu.offersEnglish(from: "it"))
        #expect(CaptionTranslateMenu.offersEnglish(from: nil))
        #expect(CaptionTranslateMenu.offersEnglish(from: "en") == false)
    }

    @Test("the old translate switch carries over once: on becomes Whisper's English, and an explicit target is left alone")
    func legacySwitchCarriesOver() {
        let on = temporaryDefaults()
        on.set(true, forKey: "liveCaptionsTranslate")
        #expect(CaptionTranslateTarget.migrated(from: on) == "whisper-en")
        #expect(on.object(forKey: "liveCaptionsTranslate") == nil)
        on.set("es", forKey: SettingKey.liveCaptionsTranslateTarget.rawValue)
        #expect(CaptionTranslateTarget.migrated(from: on) == "es")

        let off = temporaryDefaults()
        off.set(false, forKey: "liveCaptionsTranslate")
        #expect(CaptionTranslateTarget.migrated(from: off) == "")

        let fresh = temporaryDefaults()
        #expect(CaptionTranslateTarget.migrated(from: fresh) == "")
    }
}
