import Foundation
import ParolaCore

/// What the translation strip says about the open entry's automatic translation.
enum AutoTranslationNotice: Equatable {
    case translating(target: String)
    case waiting(target: String)
    case failed(target: String)
    case needsDownload(AutoTranslationQueue.Pair)
    case downloading(AutoTranslationQueue.Pair)
}

extension AppModel {
    typealias AutoTranslateJob = AutoTranslationQueue.Job
    typealias AutoTranslatePair = AutoTranslationQueue.Pair

    var autoTranslateTakes: Set<AutoTranslateTake> {
        get { AutoTranslateTake.parse(autoTranslateTakesRaw) }
        set { autoTranslateTakesRaw = AutoTranslateTake.raw(newValue) }
    }

    var autoTranslateEngine: AutoTranslateEngine {
        get { AutoTranslateEngine(rawValue: autoTranslateEngineRaw) ?? .apple }
        set { autoTranslateEngineRaw = newValue.rawValue }
    }

    var autoTranslateRules: [AutoTranslateRule] {
        get { AutoTranslateRule.parse(autoTranslateRulesJSON) }
        set { autoTranslateRulesJSON = AutoTranslateRule.json(newValue) }
    }

    var autoTranslationNotice: AutoTranslationNotice? {
        guard let id = selectedEntryID else { return nil }
        if let pair = autoTranslation.waitingForDownload[id] {
            return autoTranslation.downloading == pair ? .downloading(pair) : .needsDownload(pair)
        }
        guard transcript?.translation == nil else { return nil }
        if let job = autoTranslation.job(for: id) {
            return autoTranslation.current?.entryID == id ? .translating(target: job.target) : .waiting(target: job.target)
        }
        if let target = autoTranslation.failedTargets[id] { return .failed(target: target) }
        return nil
    }

    /// The language a landed entry is translated into on its own, or nil when it stays as it is.
    func autoTranslateTarget(for entry: LibraryEntry, landing: RunLanding) -> String? {
        guard let take = AutoTranslateTake(landing.kind, category: entry.category) else { return nil }
        let folder = take == .watchedFolders ? landing.watchedOptions : nil
        switch folder?.translates {
        case false?:
            return nil
        case true?:
            break
        case nil:
            guard autoTranslate, autoTranslateTakes.contains(take) else { return nil }
        }
        let folderTarget = folder?.translates == true ? folder?.translationTarget : nil
        if let folderTarget = InstalledPairTranslator.target(folderTarget) { return folderTarget }
        if let source = InstalledPairTranslator.sourceLanguage(of: landing.transcript),
           let rule = autoTranslateRules.first(where: { InstalledPairTranslator.sameLanguage($0.source, source) }) {
            return InstalledPairTranslator.target(rule.target)
        }
        return InstalledPairTranslator.target(autoTranslateTarget)
    }

    /// Queues the entry's translation and returns at once; nil when it isn't translated.
    @discardableResult
    func queueAutoTranslation(for entry: LibraryEntry, landing: RunLanding) -> String? {
        guard let target = autoTranslateTarget(for: entry, landing: landing) else { return nil }
        if let source = InstalledPairTranslator.sourceLanguage(of: landing.transcript),
           InstalledPairTranslator.sameLanguage(source, target) { return nil }
        let engine: AutoTranslateEngine = aiEnabled ? autoTranslateEngine : .apple
        startAutoTranslation(AutoTranslateJob(entryID: entry.id, target: target, engine: engine))
        return target
    }

    func startAutoTranslation(_ job: AutoTranslateJob) {
        if autoTranslation.perform == nil {
            autoTranslation.perform = { [weak self] job in await self?.runAutoTranslation(job) ?? .skipped }
        }
        autoTranslation.enqueue(job)
    }

    private enum AutoTranslator {
        case ready(any TranscriptTranslating, batchSize: Int)
        case finished(AutoTranslationQueue.Outcome)
    }

    func runAutoTranslation(_ job: AutoTranslateJob) async -> AutoTranslationQueue.Outcome {
        guard let loaded = try? await library.load(job.entryID), loaded.entry.deletedAt == nil else { return .skipped }
        // The open transcript, edits not yet saved included; landing checks each line against the text then.
        let transcript = selectedEntryID == job.entryID ? self.transcript ?? loaded.document.transcript : loaded.document.transcript
        guard transcript.translation == nil else { return .skipped }
        let source = InstalledPairTranslator.sourceLanguage(of: transcript)
        if let source, InstalledPairTranslator.sameLanguage(source, job.target) { return .skipped }
        guard source != nil else {
            ParolaLog.notice(.library, "automatic translation skipped a transcript with no language of its own")
            return .skipped
        }
        let units = TranslationBatcher.units(from: transcript.segments)
        guard !units.isEmpty else { return .skipped }
        let translator: any TranscriptTranslating
        let batchSize: Int
        switch await autoTranslator(for: job, source: source) {
        case .finished(let outcome):
            return outcome
        case .ready(let ready, let size):
            translator = ready
            batchSize = size
        }
        var segments: [Int: String] = [:]
        var stop: AutoTranslationQueue.Outcome?
        let limit = autoTranslation.callTimeLimit
        let target = job.target
        for batch in TranslationBatcher.batches(units, limit: batchSize) {
            let call = await AsyncTimeout.run(limit) { () async -> Result<[Int: String], any Error> in
                do {
                    return .success(try await translator.translate(batch, from: source, to: target))
                } catch {
                    return .failure(error)
                }
            }
            guard let call else {
                translator.cancel()
                ParolaLog.notice(.library, "automatic translation gave up on a call that took too long")
                stop = .timedOut
                break
            }
            guard case .success(let translated) = call else {
                if case .failure(let error) = call {
                    ParolaLog.error(.library, "automatic translation stopped part way", [.error: .error(error)])
                }
                stop = .failed
                break
            }
            segments.merge(translated) { _, new in new }
        }
        guard !segments.isEmpty else { return stop ?? .failed }
        let sent = Dictionary(units.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        let translation = TranscriptTranslation(
            targetLanguage: job.target, segments: segments, createdAt: Date(), provider: translator.providerName
        )
        guard let landed = await landAutoTranslation(translation, sent: sent, for: job.entryID) else { return .skipped }
        return .landed(landed)
    }

    private func autoTranslator(for job: AutoTranslateJob, source: String?) async -> AutoTranslator {
        switch job.engine {
        case .apple:
            guard let source else { return .finished(.skipped) }
            let pair = AutoTranslatePair(source: source, target: job.target)
            switch await autoTranslatePairStatus(pair) {
            case .needsDownload: return .finished(.needsDownload(pair))
            case .unsupported:
                ParolaLog.notice(.library, "automatic translation skipped a language pair the system can't translate")
                return .finished(.skipped)
            case .installed: break
            }
            guard let installed = await translationCoordinator.installedTranslator(source: source, target: job.target) else {
                return .finished(.failed)
            }
            return .ready(installed, batchSize: TranslationBatcher.maxBatchSize)
        case .ai:
            do {
                let model = try await makeLanguageModel(for: .translation, instructions: LanguageModelTranslator.instructions)
                let name = aiService(for: resolvedLanguageModelChoice(for: .translation))?.name ?? "apple-intelligence"
                return .ready(LanguageModelTranslator(model: model, providerName: name), batchSize: LanguageModelTranslator.batchSize)
            } catch {
                ParolaLog.error(.ai, "automatic translation could not reach its model", [.error: .error(error)])
                return .finished(.failed)
            }
        }
    }

    private func autoTranslatePairStatus(_ pair: AutoTranslatePair) async -> InstalledPairTranslator.PairStatus {
        if let override = autoTranslation.pairStatusOverride { return override(pair) }
        if translationCoordinator.usesStandIn { return .installed }
        return await InstalledPairTranslator.status(from: pair.source, to: pair.target)
    }

    /// Lands only on an entry that still has no translation, and only the lines whose words are still the ones sent.
    func landAutoTranslation(
        _ translation: TranscriptTranslation, sent: [Int: String], for entryID: LibraryEntry.ID
    ) async -> TranscriptTranslation? {
        guard let stored = try? await library.load(entryID), stored.entry.deletedAt == nil else { return nil }
        if selectedEntryID == entryID, let live = transcript {
            guard let kept = Self.keptAutoTranslation(translation, sent: sent, over: live) else { return nil }
            transcript?.translation = kept
            await persistTranslation(kept, for: entryID)
            return kept
        }
        let landed: TranscriptTranslation
        do {
            let stored = try await library.mutateTranscript(for: entryID, reindex: false) { stored in
                if let kept = Self.keptAutoTranslation(translation, sent: sent, over: stored) { stored.translation = kept }
            }
            guard let saved = stored.translation, saved.createdAt == translation.createdAt else { return nil }
            landed = saved
        } catch LibraryStore.LibraryError.notFound {
            return nil
        } catch {
            ParolaLog.error(.library, "automatic translation could not be saved", [.error: .error(error)])
            return nil
        }
        // Opened while the write was on its way: the screen takes what the store now holds.
        if selectedEntryID == entryID, let live = transcript, live.translation == nil {
            transcript?.translation = Self.keptAutoTranslation(landed, sent: sent, over: live)
        }
        return landed
    }

    nonisolated static func keptAutoTranslation(
        _ translation: TranscriptTranslation, sent: [Int: String], over transcript: Transcript
    ) -> TranscriptTranslation? {
        guard transcript.translation == nil else { return nil }
        let current = Dictionary(
            TranslationBatcher.units(from: transcript.segments).map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first }
        )
        var kept = translation
        kept.segments = translation.segments.filter { id, _ in current[id] != nil && current[id] == sent[id] }
        return kept.segments.isEmpty ? nil : kept
    }

    /// The download the open entry's notice offers, through the main window's handshake; every entry waiting on the pair then translates.
    func downloadAutoTranslationPair() async {
        guard let id = selectedEntryID, let pair = autoTranslation.waitingForDownload[id], autoTranslation.downloading == nil else {
            return
        }
        autoTranslation.downloading = pair
        let ready = await translationCoordinator.prepare(source: pair.source, target: pair.target)
        autoTranslation.downloading = nil
        guard ready else { return }
        for entryID in autoTranslation.releaseWaiting(on: pair) {
            startAutoTranslation(AutoTranslateJob(entryID: entryID, target: pair.target, engine: .apple))
        }
    }

    func dismissAutoTranslationNotice() {
        guard let id = selectedEntryID else { return }
        autoTranslation.dismissNotice(for: id)
    }

    static func pairName(_ pair: AutoTranslatePair) -> String {
        "\(SupportedLanguages.displayName(for: pair.source)) → \(SupportedLanguages.displayName(for: pair.target))"
    }

    // MARK: - Translated subtitles

    /// Writes the translated copies the auto-export rules ask for once the translation lands, beside the originals as they were written.
    @discardableResult
    func exportTranslatedSubtitles(
        of entry: LibraryEntry, landing: RunLanding, originals: Task<[ExportJobResult], Never>?
    ) -> Task<Void, Never>? {
        let route = sidecarRoute(audioSource: landing.audioSource, source: landing.source)
        let fileExtension = landing.audioSource?.pathExtension ?? "vtt"
        guard let originals, route != .none, wantsTranslatedSubtitles(sourceExtension: fileExtension) else { return nil }
        let task = Task { [weak self] in
            guard let self else { return }
            let outcome = await autoTranslation.outcome(for: entry.id)
            guard case .landed(let translation) = outcome else {
                noteUntranslatedSubtitles(outcome)
                return
            }
            guard Self.covers(translation, every: landing.transcript) else {
                noteUntranslatedSubtitles(because: String(localized: "The translation didn't cover every line."))
                return
            }
            var transcript = landing.transcript
            transcript.translation = translation
            let jobs = SidecarExportPlanner.translationPlan(
                rules: autoExportRules, library: exportPresets, sourceExtension: fileExtension,
                language: translation.targetLanguage, originals: await originals.value
            )
            guard !jobs.isEmpty else { return }
            switch route {
            case .besideSource(let url):
                noteSidecarFailures(await ExportRunner.run(jobs, transcript: transcript), beside: url)
            case .autoExportFolder:
                guard let folder = autoExportFolder, case .resolved(let url, _) = await Self.resolve(folder) else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                let results = await ExportRunner.run(jobs, transcript: transcript)
                if scoped { url.stopAccessingSecurityScopedResource() }
                if let error = results.lazy.compactMap(\.error).first {
                    noteAutoExport(.autoExportFailed(error), key: Self.exportFailureKey(error))
                }
            case .none:
                break
            }
        }
        autoTranslation.lastExport = task
        return task
    }

    nonisolated static func covers(_ translation: TranscriptTranslation, every transcript: Transcript) -> Bool {
        TranslationBatcher.units(from: transcript.segments).allSatisfy { translation.segments[$0.id] != nil }
    }

    private func wantsTranslatedSubtitles(sourceExtension: String) -> Bool {
        AutoExportEngine.plannedPresets(
            rules: autoExportRules.filter(\.addsTranslation), sourceExtension: sourceExtension, presets: exportPresets
        ).contains { ExportStyle.style(for: $0.spec.format) == .subtitles }
    }

    private func noteUntranslatedSubtitles(_ outcome: AutoTranslationQueue.Outcome) {
        switch outcome {
        case .needsDownload(let pair):
            noteUntranslatedSubtitles(because: String(localized: "Download \(Self.pairName(pair)) from the transcript to add it."))
        case .timedOut:
            noteUntranslatedSubtitles(because: String(localized: "The translation took too long."))
        case .failed:
            noteUntranslatedSubtitles(because: String(localized: "The translation didn't finish."))
        case .landed, .skipped:
            break
        }
    }

    private func noteUntranslatedSubtitles(because reason: String) {
        noteAutoExport(
            ExportNotice(
                message: String(localized: "Subtitles were exported without a translated copy. \(reason)"),
                failures: [], folder: nil, tone: .info
            ),
            key: "autoTranslatedSubtitles|\(reason)"
        )
    }
}
