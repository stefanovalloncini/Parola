import Foundation
import os
import Testing
@testable import ParolaCore
@testable import ParolaDictation

@Suite("Dictate and translate")
struct DictationTranslationTests {
    private struct Broke: Error {}

    private static let said = "ci vediamo domani alle tre.\nPorta il contratto firmato"
    private static let aimed = "See you tomorrow at three.\nBring the signed contract"

    private static let english: DictationTranslation.Translate = { texts in
        texts.map { ["ci vediamo domani alle tre.": "See you tomorrow at three.", "Porta il contratto firmato": "Bring the signed contract"][$0] ?? $0 }
    }

    private func processor(
        prompt: Prompt? = nil, snippets: [Snippet] = [], pair: DictationTranslation.Pair,
        reply: @escaping @Sendable (Prompt, String) async throws -> String? = { _, _ in throw Broke() }
    ) -> PromptDictationProcessor {
        var processor = PromptDictationProcessor(defaultPrompt: prompt, language: "it", cleanupRunner: reply)
        processor.translation = DictationTranslation(target: "en", targetName: "English", spoken: "it", pair: { _ in pair })
        processor.snippets = snippets.isEmpty ? nil : SnippetExpander(snippets: snippets)
        return processor
    }

    @Test("a translation that comes back in part never goes in: the spoken words do, once and whole", arguments: [
        { texts in ["See you tomorrow at three."] + texts.dropFirst().map { _ in nil } },
        { texts in texts.map { _ in "  " } },
        { _ in ["See you tomorrow at three."] },
        { _ in throw Broke() },
    ] as [DictationTranslation.Translate])
    func partIsNeverInserted(translate: @escaping DictationTranslation.Translate) async {
        let typed = CapturedInsertionStore()
        let report = OSAllocatedUnfairLock<DictationTakeReport?>(initialState: nil)
        let processor = processor(pair: .ready(translate))
        let coordinator = DictationCoordinator(
            hotkey: QuietHotkey(), recorder: SayingRecorder(words: Self.said), inserter: CapturingTextInserter(store: typed),
            configurationProvider: {
                DictationPipelineConfiguration(postProcessor: processor, bind: { _ in
                    DictationTakeBinding(postProcessor: processor, inserter: CapturingTextInserter(store: typed), translatesInto: "en")
                })
            },
            onTakeFinished: { finished in report.withLock { $0 = finished } }
        )
        await coordinator.startMonitoring()
        await coordinator.handle(.press)
        await coordinator.handle(.release)
        await coordinator.drain()
        #expect(typed.all() == [Self.said])
        let finished = report.withLock { $0 }
        #expect(finished?.cleanupFailure == .notTranslated(.incomplete))
        #expect(finished?.translatesInto == "en")
        #expect(finished.flatMap { DictationHistoryPolicy.record(for: $0) }?.translatedInto == nil)
        await coordinator.stopMonitoring()
    }

    @Test("a whole translation keeps its lines, and the words already in the target go in as they are")
    func wholeTranslation() async {
        let translated = await processor(pair: .ready(Self.english)).processReporting("  - ci vediamo domani alle tre.\n\nPorta il contratto firmato")
        #expect(translated == ProcessedText(text: "  - See you tomorrow at three.\n\nBring the signed contract"))

        let refuses = processor(pair: .ready { _ in throw Broke() })
        let already = "See you tomorrow at three, and please bring the signed contract with you."
        #expect(await refuses.processReporting(already) == ProcessedText(text: already))
        #expect(await refuses.processReporting("42") == ProcessedText(text: "42"))
    }

    @Test("without the languages, words go to a model only when a style sends them there already")
    func noSecondService() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let model: @Sendable (Prompt, String) async throws -> String? = { prompt, _ in
            calls.withLock { $0.append(prompt.instructions) }
            return Self.aimed
        }
        let plain = await processor(pair: .notInstalled, reply: model).processReporting(Self.said)
        #expect(plain == ProcessedText(text: Self.said, cleanupFailure: .notTranslated(.languagesMissing(source: "it", target: "en"))))
        #expect(calls.withLock { $0 }.isEmpty)

        let style = Prompt(name: "Email", instructions: "Write an email.")
        let rewritten = await processor(prompt: style, pair: .notInstalled, reply: model).processReporting(Self.said)
        #expect(rewritten == ProcessedText(text: Self.aimed, cleanedUp: true, styleID: style.id.uuidString))
        #expect(calls.withLock { $0 }.count == 1)
        #expect(calls.withLock { $0 }.first?.contains("English") == true)
    }

    @Test("a model's reply that was cut off or is partly in the spoken language goes no further", arguments: [true, false])
    func modelReplyInPart(isCut: Bool) async {
        let style = Prompt(name: "Email", instructions: "Write an email.")
        let result = await processor(prompt: style, pair: .unsupported) { _, _ in
            if isCut { throw ReplyCutOff() }
            return "See you tomorrow at three. Porta anche il contratto firmato, per favore."
        }.processReporting("ci vediamo domani alle tre")
        #expect(result == ProcessedText(text: "Ci vediamo domani alle tre", cleanupFailure: .notTranslated(isCut ? .replyCutOff : .incomplete)))
    }

    @Test("names from the word list stay as written, by the translator and by a model; an everyday word it writes is translated")
    func wordListNamesStay() async {
        let kept = FindReplaceRule.keptInTranslation([
            FindReplaceRule(find: "parola", replace: "Parola"), FindReplaceRule(find: "cmq", replace: "comunque"),
            FindReplaceRule(find: "lucìa", replace: "Lucia", enabled: false),
        ])
        #expect(kept == ["Parola"])
        var translator = processor(snippets: [Snippet(trigger: "la mia mail", replacement: "anna.b@example.com")], pair: .ready { texts in
            texts.map { ["Apri {{2}} e scrivi a {{1}}, comunque": "Open {{2}} and write to {{1}} anyway"][$0] }
        })
        translator.translation?.kept = kept
        #expect(await translator.process("Apri Parola e scrivi a la mia mail, comunque") == "Open Parola and write to anna.b@example.com anyway")

        var model = processor(prompt: Prompt(name: "Email", instructions: "e"), pair: .notInstalled) { _, input in input.replacingOccurrences(of: "Apri", with: "Open").replacingOccurrences(of: "Parola", with: "Word") }
        model.translation?.kept = kept
        #expect(await model.process("Apri Parola") == "Open Parola")
    }

    @Test("a snippet goes in as written, also when the translator bends its mark", arguments: [true, false])
    func snippetsStayAsWritten(isBent: Bool) async {
        let sent = OSAllocatedUnfairLock<[String]>(initialState: [])
        let result = await processor(snippets: [Snippet(trigger: "la mia mail", replacement: "anna.b@example.com")], pair: .ready { texts in
            sent.withLock { $0 += texts }
            return texts.map { text in
                if text.contains("{{") { return isBent ? "Write to { 1 today" : "Write to {{1}} today" }
                return ["scrivi a": "Write to", "oggi": "today"][text]
            }
        }).processReporting("scrivi a la mia mail oggi")
        #expect(result == ProcessedText(text: "Write to anna.b@example.com today", holdsSnippets: true))
        #expect(!sent.withLock { $0 }.joined().contains("anna"))
    }
}

private actor QuietHotkey: HotkeyMonitor {
    func start(handler: @escaping @Sendable (HotkeyEvent) -> Void) async {}
    func stop() async {}
}

private struct SayingRecorder: DictationRecorder {
    let words: String
    func start() async throws {}
    func stopAndTranscribe() async throws -> String { words }
}
