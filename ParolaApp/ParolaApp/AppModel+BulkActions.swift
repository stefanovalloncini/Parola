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

extension AppModel {

    private func entries(_ ids: [LibraryEntry.ID]) -> [LibraryEntry] {
        var seen = Set<LibraryEntry.ID>()
        return ids.compactMap { id in seen.insert(id).inserted ? libraryEntry(id: id) : nil }
    }

    // MARK: - Transcribe Again

    func askToTranscribeEntriesAgain(_ ids: [LibraryEntry.ID]) {
        guard features.isEnabled(.batch) else { return }
        let chosen = entries(ids)
        let ready = chosen.filter(Self.hasStoredAudio).map(\.id)
        guard !ready.isEmpty else { return }
        pendingBulkRetranscribe = BulkRetranscribeAsk(
            entryIDs: ready, skipped: chosen.count - ready.count, modelLabel: Self.modelLabel(selectedModel),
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
        let chosen = entries(ids).filter(Self.hasStoredAudio)
        guard !chosen.isEmpty else { return }
        if takeIsRunning {
            noteRunWaitsForTake()
            return
        }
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
                entryID: entry.id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: showAITitles),
                source: entry.manifest.source
            )
            jobs.append(job)
        }
        addBatchJobs(jobs)
    }

    /// A re-run of a meeting's stereo take labels your side and reads the engine's mono mix, as the single Transcribe Again does.
    func batchJobInput(for job: BatchJob, options queued: TranscriptionOptions) async throws -> BatchJobInput {
        var options = queued
        if let rerun = batchReruns[job.id], let model = options.model {
            options.diarize = makeOptions(task: .transcribe, model: model, language: nil, source: rerun.source).diarize
        } else if job.tracks == nil, let chosen = Self.chosenModel(
            current: batchJobs.first { $0.id == job.id }?.model, queued: job.model,
            installed: Set(transcribeAgainModels.map(\.id)), fallback: selectedModel
        ) {
            options = makeOptions(task: translate ? .translate : .transcribe, model: chosen, language: options.language)
        }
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
