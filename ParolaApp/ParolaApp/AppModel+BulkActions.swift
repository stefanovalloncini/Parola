import Foundation
import ParolaCore

/// A queued job that runs an entry's own audio again; its queue row carries the entry's title, not the audio file's name.
struct BatchRerun: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let title: String
    let source: EntrySource
}

/// A bulk re-run waiting on its alert: the entries that kept their audio, and how many the selection lost to a missing one.
struct BulkRetranscribeAsk: Equatable, Sendable {
    let entryIDs: [LibraryEntry.ID]
    let skipped: Int
    let modelLabel: String
    /// At least one entry was made from one file per speaker, and its run will read their mix.
    var fromTracks = false
}

/// A Delete Audio for several entries waiting on its alert: those whose audio can go, the bytes that frees, and how many the selection skips.
struct BulkAudioDeletionAsk: Equatable, Sendable {
    let entryIDs: [LibraryEntry.ID]
    let bytes: Int64
    let skipped: Int
}

extension AppModel {

    private func entries(_ ids: [LibraryEntry.ID]) -> [LibraryEntry] {
        var seen = Set<LibraryEntry.ID>()
        return ids.compactMap { id in seen.insert(id).inserted ? libraryEntry(id: id) : nil }
    }

    // MARK: - Transcribe Again

    func askToTranscribeEntriesAgain(_ ids: [LibraryEntry.ID]) {
        guard features.isEnabled(.batch) else { return }
        let chosen = entries(ids)
        let ready = chosen.filter { Self.hasStoredAudio($0) && !entryTrims.isBusy($0.id) }.map(\.id)
        guard !ready.isEmpty else { return }
        pendingBulkRetranscribe = BulkRetranscribeAsk(
            entryIDs: ready, skipped: chosen.count - ready.count, modelLabel: Self.modelLabel(settings.selectedModel),
            fromTracks: chosen.contains { ready.contains($0.id) && $0.manifest.conversationSpeakers != nil }
        )
    }

    func confirmTranscribeEntriesAgain() {
        guard let ask = pendingBulkRetranscribe else { return }
        pendingBulkRetranscribe = nil
        transcribeEntriesAgain(ask.entryIDs)
    }

    /// Queues each entry's own audio as a batch job, in the order given; each result replaces the entry's transcript, as Transcribe Again does.
    func transcribeEntriesAgain(_ ids: [LibraryEntry.ID]) {
        guard features.isEnabled(.batch) else { return }
        let chosen = entries(ids).filter { Self.hasStoredAudio($0) && !entryTrims.isBusy($0.id) }
        guard !chosen.isEmpty else { return }
        if takeIsRunning {
            noteRunWaitsForTake()
            return
        }
        for entry in chosen { keepAudio(of: entry.id) }
        if transcribeTaskRunning {
            let waiting = Set(deferredReruns)
            deferredReruns.append(contentsOf: chosen.map(\.id).filter { !waiting.contains($0) })
            return
        }
        let queued = Set(batchJobs.filter { $0.status == .pending || $0.status == .transcribing }.compactMap { batchReruns[$0.id]?.entryID })
        var jobs: [BatchJob] = []
        for entry in chosen where !queued.contains(entry.id) {
            guard let name = entry.manifest.audioFilename else { continue }
            let job = BatchJob(url: entry.bundleURL.appendingPathComponent(name))
            batchReruns[job.id] = BatchRerun(
                entryID: entry.id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles),
                source: entry.manifest.source
            )
            jobs.append(job)
        }
        addBatchJobs(jobs)
    }

    func batchJobInput(for job: BatchJob, options queued: TranscriptionOptions) async throws -> BatchJobInput {
        batchJobsTranscribing.remove(job.id)
        let input = try await chooseBatchJobInput(for: job, options: queued)
        if input.options.task == .transcribe { batchJobsTranscribing.insert(job.id) }
        return input
    }

    /// A re-run of a meeting's stereo take labels your side and reads the engine's mono mix, as the single Transcribe Again does.
    /// A file queued with its own choices runs on this Mac, in its own language.
    private func chooseBatchJobInput(for job: BatchJob, options queued: TranscriptionOptions) async throws -> BatchJobInput {
        let choices = job.tracks == nil && batchReruns[job.id] == nil ? batchJobChoices[job.id] : nil
        if job.tracks == nil, batchReruns[job.id] == nil, choices == nil, let cloud = batchCloudTarget(for: job.id) {
            let options = makeOptions(
                task: settings.translate ? .translate : .transcribe, model: queued.model ?? settings.selectedModel, language: queued.language, cloud: cloud
            )
            batchRunModel = nil
            return BatchJobInput(source: job.url, options: options)
        }
        var options = queued
        if let rerun = batchReruns[job.id], let model = options.model {
            options.diarize = makeOptions(task: .transcribe, model: model, language: nil, source: rerun.source).diarize
        } else if job.tracks == nil, let chosen = Self.chosenModel(
            current: batchJobs.first { $0.id == job.id }?.model, queued: job.model,
            installed: Set(transcribeAgainModels.map(\.id)), fallback: settings.selectedModel
        ) {
            options = makeOptions(task: settings.translate ? .translate : .transcribe, model: chosen, language: options.language)
        }
        if let choices, choices.language != nil { options.language = choices.languageForRun }
        if job.tracks != nil {
            let input = conversationInput(for: job, options: options)
            batchRunModel = input.options.model
            return input
        }
        batchRunModel = options.model
        let plain = BatchJobInput(source: job.url, options: options)
        guard let rerun = batchReruns[job.id], await isMeetingStereo(job.url, source: rerun.source) else { return plain }
        var source = job.url
        if let engineFile = try await meetingEngineFile(for: job.url, model: options.model) {
            source = engineFile
            batchMeetingScratch[job.id] = engineFile
        }
        return BatchJobInput(source: source, options: meetingOptions(options, stereo: job.url))
    }

    /// The run holds its own copy of the jobs, so a model picked after it started is read from the list; nil keeps the run's options.
    nonisolated static func chosenModel(current: String?, queued: String?, installed: Set<String>, fallback: String) -> String? {
        guard current != nil || queued != nil else { return nil }
        return current.flatMap { installed.contains($0) ? $0 : nil } ?? fallback
    }

    func discardBatchScratch(for id: BatchJob.ID? = nil) {
        let ids = id.map { [$0] } ?? Array(batchMeetingScratch.keys)
        discardMeetingScratch(ids.compactMap { batchMeetingScratch.removeValue(forKey: $0) })
    }

    func drainDeferredReruns() {
        let waiting = deferredReruns
        deferredReruns = []
        if !waiting.isEmpty { transcribeEntriesAgain(waiting) }
    }

    func landBatchRerun(_ job: BatchJob, _ rerun: BatchRerun, transcript: Transcript) async {
        let loaded = try? await library.load(rerun.entryID)
        var landed = transcript
        if let page = loaded?.document.transcript.sourceURL, !page.isFileURL { landed.sourceURL = page }
        var landing = loaded.map { RunLanding.rerun(of: $0, transcript: landed, library: library.libraryURL) }
            ?? RunLanding.rerun(of: rerun.entryID, transcript: landed, clearingNotes: [:])
        landing.batchJobID = job.id
        land(landing)
    }

    // MARK: - Delete Audio

    /// One entry gets the single alert; several get one alert for those the single delete would take, with the bytes measured off the main thread.
    func askToDeleteAudio(ofEntries ids: [LibraryEntry.ID]) async {
        let chosen = entries(ids)
        if chosen.count == 1 {
            askToDeleteAudio(of: chosen[0].id)
            return
        }
        let ready = chosen.filter { canDeleteAudio(of: $0.id) }
        guard !ready.isEmpty else { return }
        let bundles = ready.map(\.bundleURL)
        let bytes = (try? await OffMain.io { bundles.reduce(Int64(0)) { $0 + LibraryStore.mediaBytes(in: $1) } }) ?? 0
        pendingBulkAudioDeletion = BulkAudioDeletionAsk(entryIDs: ready.map(\.id), bytes: bytes, skipped: chosen.count - ready.count)
    }

    func confirmDeleteAudioOfEntries() {
        guard let ask = pendingBulkAudioDeletion else { return }
        pendingBulkAudioDeletion = nil
        Task { await deleteAudio(ofEntries: ask.entryIDs) }
    }

    /// One entry after another through the single delete; a refusal or failure doesn't stop the rest, and one notice counts both.
    func deleteAudio(ofEntries ids: [LibraryEntry.ID]) async {
        let chosen = entries(ids)
        var failures: [ExportNotice.Failure] = []
        for entry in chosen {
            guard let reason = await removeAudio(of: entry.id) else { continue }
            failures.append(ExportNotice.Failure(name: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles), reason: reason))
        }
        exportNotice = .audioDeleted(chosen.count - failures.count, failures: failures)
    }

    // MARK: - Send To

    /// One entry after another, as the single action sends it; a failure stays on screen over the sends that followed.
    func sendEntries(_ ids: [LibraryEntry.ID], to destinationID: UUID) async {
        var failure: DeliveryNotice?
        for id in ids {
            _ = await sendEntry(id, to: destinationID)
            if failure == nil, case .failed = deliveryNotice?.state { failure = deliveryNotice }
        }
        if let failure { deliveryNotice = failure }
    }

    // MARK: - Labels

    /// The labels at least one of the entries carries, in the order they are first met.
    func labelsInUse(by ids: [LibraryEntry.ID]) -> [String] {
        var seen = Set<String>()
        return ids.flatMap { labels(for: $0) }.filter { seen.insert($0).inserted }
    }

    /// The labels the library knows that at least one of the entries still lacks.
    func labelsToAdd(to ids: [LibraryEntry.ID]) -> [String] {
        let carried = ids.map { id in labels(for: id).map { $0.lowercased() } }
        return allKnownLabels.filter { label in
            carried.contains { !$0.contains(label.lowercased()) }
        }
    }

    func askForNewLabel(for ids: [LibraryEntry.ID]) {
        pendingNewLabelEntryIDs = ids
    }
}
