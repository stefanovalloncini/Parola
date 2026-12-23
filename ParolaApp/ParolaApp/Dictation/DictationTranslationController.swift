import Foundation
import Observation
import os
import ParolaCore
import ParolaDictation

/// Dictate and translate: what this Mac can translate a take with, and the languages it still lacks.
@MainActor
@Observable
final class DictationTranslationController {
    typealias Pair = AutoTranslationQueue.Pair

    /// The languages a take needed, or the settings name, that this Mac could download.
    private(set) var missing: Pair?
    private(set) var isDownloading = false
    private(set) var downloadFailed = false

    @ObservationIgnored private weak var coordinator: TranslationCoordinator?
    /// Test seam: stands in for what the system says about a pair.
    @ObservationIgnored var pairStatus: ((Pair) -> InstalledPairTranslator.PairStatus)?

    func connect(to coordinator: TranslationCoordinator) {
        self.coordinator = coordinator
    }

    /// What a take meant for `target` is translated with; `spoken` is nil when the language is detected.
    func translation(into target: String, spokenIn spoken: String?) -> DictationTranslation {
        DictationTranslation(
            target: target, targetName: SupportedLanguages.englishName(for: target), spoken: spoken, likely: Self.likely,
            pair: { [weak self] source in await self?.answer(for: Pair(source: source, target: target)) ?? .unsupported }
        )
    }

    private static var likely: [String] {
        Locale.preferredLanguages.prefix(4).compactMap { Locale.Language(identifier: $0).languageCode?.identifier }
    }

    /// Loads the translator while the person speaks: its first answer takes seconds, the next ones a moment.
    func warmUp(into target: String, spokenIn spoken: String?) {
        guard let source = spoken ?? Self.likely.first(where: { !InstalledPairTranslator.sameLanguage($0, target) }),
              !InstalledPairTranslator.sameLanguage(source, target) else { return }
        Task {
            if case .ready(let translate) = await answer(for: Pair(source: source, target: target)) { _ = try? await translate(["1, 2, 3"]) }
        }
    }

    private func answer(for pair: Pair) async -> DictationTranslation.Pair {
        let status = await status(of: pair)
        note(pair, status)
        switch status {
        case .needsDownload: return .notInstalled
        case .unsupported: return .unsupported
        case .installed: break
        }
        guard let translator = await coordinator?.installedTranslator(source: pair.source, target: pair.target) else { return .notInstalled }
        return .ready { texts in
            let units = texts.enumerated().map { (id: $0.offset, text: $0.element) }
            let replies = try await withTaskCancellationHandler {
                try await translator.translate(units, from: pair.source, to: pair.target)
            } onCancel: {
                translator.cancel()
            }
            return units.map { replies[$0.id] }
        }
    }

    private func status(of pair: Pair) async -> InstalledPairTranslator.PairStatus {
        if let pairStatus { return pairStatus(pair) }
        if coordinator?.usesStandIn == true { return .installed }
        return await InstalledPairTranslator.status(from: pair.source, to: pair.target)
    }

    private func note(_ pair: Pair, _ status: InstalledPairTranslator.PairStatus) {
        let lacks = status == .needsDownload ? pair : nil
        if missing != lacks, lacks != nil || missing == pair {
            missing = lacks
            downloadFailed = false
        }
    }

    /// Looks up the languages the settings ask for. With automatic detection only a take can tell what is spoken, so what the last one lacked is looked up again.
    func check(from language: String?, into target: String) async {
        if let missing, missing.target != target { self.missing = nil }
        let spoken = language.map { Pair(source: $0, target: target) } ?? missing
        guard let spoken, !InstalledPairTranslator.sameLanguage(spoken.source, target) else { return missing = nil }
        note(spoken, await status(of: spoken))
    }

    /// Asks the system for the missing languages, through the main window.
    @discardableResult
    func download() -> Task<Void, Never>? {
        guard let pair = missing, !isDownloading, let coordinator else { return nil }
        isDownloading = true
        downloadFailed = false
        return Task {
            let done = await coordinator.prepare(source: pair.source, target: pair.target)
            isDownloading = false
            if done { note(pair, .installed) } else { downloadFailed = true }
        }
    }
}

/// Whether a translated take's own words ended with a send word. The translation can't tell: it may end in one nobody said.
final class SpokenSendWord: Sendable {
    private let heard = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// The words to translate; nil when the send word was all of them, which the inserter then reads as in any take.
    func taking(from words: String) -> String? {
        let body = DictationSend.strippingEndWord(words)
        if body?.isEmpty == true { return nil }
        heard.withLock { $0 = body != nil }
        return body ?? words
    }

    func split(_ text: String, with send: DictationSend) -> (text: String, sends: Bool) {
        guard let heard = heard.withLock({ $0 }) else { return send.split(text) }
        return (text, heard || send.pressesReturn)
    }
}
