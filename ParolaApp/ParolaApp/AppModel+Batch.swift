import Foundation
import SwiftUI
import AppKit
import ParolaCore

struct BatchModelDownload: Equatable {
    let name: String
    let fraction: Double
}

extension AppModel {

    private static let batchQueueDecoder = JSONDecoder()
    private static let batchQueueEncoder = JSONEncoder()

    func startBatch(urls: [URL]) {
        startBatch(jobs: urls.map { BatchJob(url: $0) })
    }

    /// `showsActivity` is false for files a finished run drains: the page it landed on stays.
    func startBatch(jobs: [BatchJob], showsActivity: Bool = true) {
        guard features.isEnabled(.batch) else {
            phase = .failed(message: FailureText.message(for: ParolaError.featureDisabled(.batch)))
            return
        }
        // Replacing batchJobs would strand the running job and the pending ones Resume waits on.
        if batchJobs.contains(where: { $0.status == .pending || $0.status == .transcribing }) {
            addBatchJobs(jobs, showsActivity: showsActivity)
            return
        }
        // A single-file or YouTube run owns phase and transcript until it drains; starting here
        // would let both flows write them and leave whichever finished last on screen.
        if takeIsRunning || transcribeTaskRunning {
            deferBatchJobs(jobs)
            return
        }
        batchJobs = jobs
        selectedBatchJobID = jobs.first?.id
        if showsActivity { showBatchActivity() }
        runBatchTask(jobs: jobs)
    }

    /// A batch that starts or grows opens Activity, so the user sees it run; a take recording, or its Stage, keeps the screen.
    func showBatchActivity() {
        guard !takeIsRunning, route != .recording else { return }
        openQueue()
    }

    /// True while `phase` shows the running job, which the queue shows instead of the transcript route.
    var batchOwnsPhase: Bool {
        guard let batchPhaseFile else { return false }
        return phase == .transcribing(file: batchPhaseFile)
    }

    func handleBatchEvent(_ event: BatchEvent) async {
        switch event {
        case .completed(let id, _): discardBatchScratch(for: id)
        case .failed(let id, _, _), .cancelled(let id):
            discardBatchScratch(for: id)
            linkQueue.discard(id)
        case .finished: discardBatchScratch()
        default: break
        }
        switch event {
        case .started(let id):
            guard batchJobIsStillQueued(id) else {
                stopBatchRun()
                resumeWaitingBatchJobs()
                return
            }
            mutateBatchJob(id) { $0.status = .transcribing }
            batchProgress.start(id)
            let file = batchJobs.first(where: { $0.id == id })?.url ?? URL(fileURLWithPath: "/")
            batchPhaseFile = file
            postFailureBeforeBatchPhase()
            phase = .transcribing(file: file)
        case .progress(let id, let fraction):
            guard !isCancelled(id) else { return }
            if batchModelDownload != nil { batchModelDownload = nil }
            batchProgress.advance(id, to: fraction)
        case .stage(let id, let stage):
            guard !isCancelled(id) else { return }
            batchProgress.enter(stage, for: id)
        case .completed(let id, let transcript):
            guard !isCancelled(id) else {
                discardConversationFolder(id)
                return
            }
            var processed = await postProcessDetached(transcript)
            if let page = linkQueue.page(behind: id) { processed.sourceURL = page }
            // Re-check: a cancel that lands during the post-process await must not be
            // overwritten to .done, and its exports must not run.
            guard !isCancelled(id) else {
                discardConversationFolder(id)
                return
            }
            batchProgress.advance(id, to: 1)
            let finished = processed
            mutateBatchJob(id) {
                $0.status = .done
                $0.transcript = finished
                $0.segmentCount = finished.segments.count
            }
            batchProgress.end(id)
            batchRunOutcomes[id] = true
            let transcribed = batchJobsTranscribing.remove(id) != nil
            if let job = batchJobs.first(where: { $0.id == id }) {
                if let rerun = batchReruns[id] {
                    await landBatchRerun(job, rerun, transcript: processed, transcribed: transcribed)
                } else if job.tracks != nil {
                    let landing = RunLanding.batchJob(
                        job, transcript: processed, title: batchConversations[id]?.title, transcribed: transcribed
                    )
                    discardConversationScratch(after: land(landing), of: job)
                } else if let landing = linkQueue.landing(of: job, transcript: processed, transcribed: transcribed) {
                    linkQueue.discard(id, after: land(landing))
                } else {
                    land(.batchJob(job, transcript: processed, transcribed: transcribed))
                }
            }
        case .failed(let id, let reason, let error):
            guard !isCancelled(id) else { return }
            let message = error.map { FailureText.message(for: $0) } ?? FailureText.reason(reason)
            // A conversation's model or network failure would fail every job behind it too, whichever track met it.
            linkQueue.noteFailure(error)
            if let cause = error.map({ ($0 as? ConversationTrackFailure)?.underlying ?? $0 }),
               Self.stopsWatchedLane(cause) || LinkQueue.stopsQueue(cause) {
                holdBatch(after: id, saying: Self.offlineMessage(for: cause) ?? FailureText.message(for: cause))
                return
            }
            mutateBatchJob(id) { $0.status = .failed; $0.error = message }
            batchProgress.end(id)
            batchRunOutcomes[id] = false
            discardConversationFolder(id)
        case .cancelled(let id):
            mutateBatchJob(id) { $0.status = .cancelled }
            discardConversationFolder(id)
            batchRunOutcomes[id] = nil
        case .finished:
            batchModelDownload = nil
            postFailureBeforeBatchPhase()
            phase = .ready
            batchPhaseFile = nil
            refreshLibraryOnceBatchAddsLand()
            // The pending wave ends in another .finished, and the batch lets go of the foreground there.
            let pending = batchJobs.filter { $0.status == .pending && !heldBatchJobIDs.contains($0.id) }
            if pending.isEmpty {
                batchTask = nil
                // One sound for the run that just ended, whatever mix of done and failed it ended with.
                let ended = finishedBatchRun()
                if !batchRunCancelled { runFinished(ended) }
            } else if batchQueuePaused {
                // The run's outcomes wait too: the queue rings once, when Resume Queue lets it drain.
                batchTask = nil
            } else {
                resumeBatch(pendingJobs: pending)
            }
        }
    }

    /// A failure from outside the batch, an open or a save, would vanish under the batch's own phase.
    private func postFailureBeforeBatchPhase() {
        if case .failed(let message) = phase { postFailureNotice(message) }
    }

    /// The first job downloads the model for the rest; the Queue shows it, since the job's own row would sit at 0 %.
    func noteBatchModelDownload(_ model: String, fraction: Double) {
        let model = batchRunModel ?? model
        guard batchTask != nil, fraction < 1 else {
            batchModelDownload = nil
            return
        }
        batchModelDownload = BatchModelDownload(name: ModelCatalog.variant(id: model)?.displayName ?? model, fraction: fraction)
    }

    /// A model, download or network failure would fail every file in turn, so the files wait for Resume and it is said once.
    private func holdBatch(after id: BatchJob.ID, saying message: String) {
        mutateBatchJob(id) {
            $0.status = .pending
            $0.error = nil
        }
        batchProgress.reset(id)
        batchRunOutcomes[id] = nil
        stopBatchRun()
        postFailureNotice(message)
    }

    /// Every way a run ends short of its .finished: the refresh and the phase that event would have settled happen here.
    private func stopBatchRun() {
        batchTask?.cancel()
        batchTask = nil
        batchModelDownload = nil
        discardBatchScratch()
        linkQueue.discardDownloads()
        if batchOwnsPhase { phase = transcript == nil ? .idle : .ready }
        batchPhaseFile = nil
        if !batchLibraryAdds.isEmpty { refreshLibraryOnceBatchAddsLand() }
    }

    /// Refreshed before the last add returns, the list would miss that file until something else refreshed it.
    private func refreshLibraryOnceBatchAddsLand() {
        let adds = batchLibraryAdds
        batchLibraryAdds = []
        guard !adds.isEmpty else {
            refreshLibrary()
            return
        }
        batchClosingRefresh = Task { [weak self] in
            for add in adds { _ = try? await add.value }
            self?.refreshLibrary()
        }
    }

    /// A finished job whose library add hasn't returned: its own copy, with no entry to save edits to yet.
    private func showUnsavedBatchJob(_ id: BatchJob.ID, _ transcript: Transcript) {
        let landing = Self.landingSignposter.beginInterval("install")
        defer { Self.landingSignposter.endInterval("install", landing) }
        loadEntryGeneration &+= 1
        clearDerivedArtifacts()
        selectedEntryID = nil
        self.transcript = transcript
        unsavedBatchJobOnScreen = UnsavedBatchJob(jobID: id, install: derivedArtifactsGeneration)
    }

    /// An edit made before the entry exists goes back into the job, so it reaches the entry when the add lands.
    func keepUnsavedBatchEdit() {
        guard selectedEntryID == nil, let transcript, let screen = unsavedBatchJobOnScreen,
              screen.install == derivedArtifactsGeneration else { return }
        unsavedBatchEdits.insert(screen.jobID)
        if let index = batchJobs.firstIndex(where: { $0.id == screen.jobID }), batchJobs[index].entryID == nil {
            batchJobs[index].transcript = transcript
        }
    }

    /// From here the entry holds the transcript: the job lets go of its copy, and a copy still on screen becomes the entry.
    func landBatchJobEntry(_ entryID: LibraryEntry.ID, jobID: BatchJob.ID) {
        let edited = unsavedBatchEdits.remove(jobID) != nil
        let jobCopy = batchJobs.first(where: { $0.id == jobID })?.transcript
        mutateBatchJob(jobID) {
            $0.entryID = entryID
            $0.transcript = nil
        }
        saveBatchQueueSnapshot()
        if let screen = unsavedBatchJobOnScreen, screen.jobID == jobID {
            unsavedBatchJobOnScreen = nil
            if screen.install == derivedArtifactsGeneration, selectedEntryID == nil {
                selectLanded(entryID)
                if edited { persistCurrentTranscriptIfLoaded() }
                return
            }
        }
        if edited, let jobCopy {
            Task { [library] in
                try? await library.updateTranscript(jobCopy, for: entryID)
            }
        }
    }

    private func resumeBatch(pendingJobs: [BatchJob]) {
        runBatchTask(jobs: pendingJobs)
    }

    private func resumeWaitingBatchJobs() {
        let remaining = batchJobs.filter { $0.status == .pending && !heldBatchJobIDs.contains($0.id) }
        if !remaining.isEmpty { resumeBatch(pendingJobs: remaining) }
    }

    /// The run holds its own copy of the jobs: one taken off the list or cancelled since must not start.
    func batchJobIsStillQueued(_ id: BatchJob.ID) -> Bool {
        guard let job = batchJobs.first(where: { $0.id == id }) else { return false }
        return job.status != .cancelled
    }

    /// Asked as each job's turn comes: only the first waiting job in the list's order goes, so a move made while another job runs holds.
    /// A waiting job turned down here stays pending, and the wave's closing `.finished` starts the next wave on it.
    func batchJobIsNextToRun(_ id: BatchJob.ID) -> Bool {
        guard !batchQueuePaused, batchJobIsStillQueued(id) else { return false }
        return batchJobs.first { $0.status == .pending && !heldBatchJobIDs.contains($0.id) }?.id == id
    }

    private func runBatchTask(jobs: [BatchJob]) {
        guard !batchQueuePaused else { return }
        batchRunCancelled = false
        batchTask?.cancel()
        let queue = BatchQueue(session: session, features: features)
        // A re-run keeps what the transcript already says; translating would replace it.
        let opts = jobs.allSatisfy({ batchReruns[$0.id] != nil })
            ? makeOptions(task: .transcribe, model: settings.selectedModel, language: settings.selectedLanguage) : currentOptions
        let model = opts.model ?? settings.selectedModel
        batchTask = Task { @MainActor [weak self] in
            self?.modelResidency.sessionRunBegan()
            defer { self?.modelResidency.sessionRunEnded() }
            let events = await queue.process(
                jobs: jobs, options: opts,
                stillQueued: { [weak self] id in await self?.batchJobIsNextToRun(id) ?? false },
                inputFor: { [weak self] job, options in
                    try await self?.batchJobInput(for: job, options: options) ?? BatchJobInput(source: job.url, options: options)
                },
                downloadProgress: { [weak self] fraction in
                    Task { @MainActor [weak self] in self?.noteBatchModelDownload(model, fraction: fraction) }
                }
            )
            for await event in events {
                if Task.isCancelled { break }
                await self?.handleBatchEvent(event)
            }
        }
    }

    func addBatchFiles(_ urls: [URL]) {
        addBatchJobs(urls.map { BatchJob(url: $0) })
    }

    func addBatchJobs(_ jobs: [BatchJob], showsActivity: Bool = true) {
        guard features.isEnabled(.batch) else {
            phase = .failed(message: FailureText.message(for: ParolaError.featureDisabled(.batch)))
            return
        }
        guard !jobs.isEmpty else { return }
        if batchIsRunning {
            batchJobs.append(contentsOf: jobs)
            if showsActivity { showBatchActivity() }
        } else if batchJobs.isEmpty {
            startBatch(jobs: jobs, showsActivity: showsActivity)
        } else if takeIsRunning || transcribeTaskRunning {
            deferBatchJobs(jobs)
        } else {
            batchJobs.append(contentsOf: jobs)
            resumeBatch(pendingJobs: jobs)
            if showsActivity { showBatchActivity() }
        }
    }

    /// A file waits as its URL, as any arrival does; a conversation's URL is a mix not yet written, a link belongs in the Queue, and a file's own choices go with its job, so those wait as their jobs.
    private func deferBatchJobs(_ jobs: [BatchJob]) {
        let asJobs = { (job: BatchJob) in job.tracks != nil || job.url.isWebLink || self.batchJobChoices[job.id] != nil }
        deferredArrivals.append(contentsOf: jobs.filter { !asJobs($0) }.map(\.url))
        deferredJobs.append(contentsOf: jobs.filter(asJobs))
        if takeIsRunning { noteRunWaitsForTake() } else { noteArrivalWaitsForRun() }
    }

    /// A run, a take, a batch in flight or the duplicate sheet: what the parked arrivals wait for.
    var foregroundIsHeld: Bool {
        linkArrivalsDeferred || recordingActive || duplicateImport != nil
    }

    /// The one place a drain is scheduled: on the next turn, if nothing holds the foreground by then, what waited goes.
    func foregroundLetGo() {
        guard arrivalDrain == nil else { return }
        arrivalDrain = Task { [weak self] in
            guard let self else { return }
            if !foregroundIsHeld { await dropParkedFilesThatAreGone() }
            arrivalDrain = nil
            guard !foregroundIsHeld else { return }
            offerCallHeldByTake()
            calendarMeetings.recheck()
            // A link or a project opens on the page, which the notepad of a take that just landed may still have, and what a recovery offer starts would cut it off. A quit leaves them all in the queue file.
            if !quitPending, pendingRecovery == nil, recording?.waitsForNotepad != true { drainDeferredArrivals() }
            if let pausedAt = watchedLanePausedAt, foregroundClaims != pausedAt, !watchedLaneWaitsForRetry { resumeWatchedLane() }
            pumpLivePasses()
            pumpWatchedLane()
        }
    }

    /// A file deleted while it waited, or a burn cancelled mid-write, leaves nothing to open. Off main and
    /// bounded: a stalled share keeps its files, and the run's own bounded read reports them.
    private func dropParkedFilesThatAreGone() async {
        let parked = deferredArrivals
        guard !parked.isEmpty else { return }
        let probe = parkedFileProbe
        let checked = await BoundedFileRead.run(deadline: fileReadDeadline) {
            Set(parked.filter(probe))
        }
        guard case .done(let present) = checked else { return }
        let gone = Set(parked).subtracting(present)
        deferredArrivals.removeAll { gone.contains($0) }
    }

    /// Waits for a scheduled drain, and for any drain it scheduled in turn.
    func awaitArrivalDrain() async {
        while let drain = arrivalDrain {
            await drain.value
        }
    }

    func drainDeferredArrivals() {
        guard !deferredArrivals.isEmpty || !deferredLinks.isEmpty || !deferredReruns.isEmpty || !deferredJobs.isEmpty else { return }
        let urls = deferredArrivals
        deferredArrivals = []
        let parolaURLs = urls.filter(DroppedFiles.isProject)
        let subtitleURLs = urls.filter(Self.isSubtitleImport)
        let audioURLs = urls.filter { !DroppedFiles.isProject($0) && !Self.isSubtitleImport($0) }
        // Subtitles first: a batch kicked off by addBatchFiles could flip batchIsRunning and re-defer them.
        for url in subtitleURLs { importSubtitle(fileURL: url) }
        if !audioURLs.isEmpty {
            if features.isEnabled(.batch) {
                importBatchFiles(audioURLs, showsActivity: false)
            } else {
                transcribe(fileURL: audioURLs[0])
                deferredArrivals.append(contentsOf: audioURLs.dropFirst())
            }
        }
        for url in parolaURLs {
            Task { [weak self] in await self?.openProjectDocument(at: url) }
        }
        let waitingJobs = deferredJobs
        deferredJobs = []
        if !waitingJobs.isEmpty { addBatchJobs(waitingJobs, showsActivity: false) }
        drainDeferredReruns()
        let links = deferredLinks
        deferredLinks = []
        for link in links {
            switch link {
            case .transcribe(let urlString): transcribeYouTube(urlString: urlString)
            case .subtitles(let urlString): fetchYouTubeSubs(urlString: urlString)
            }
        }
    }

    // MARK: - Queue persistence across quit

    var batchQueueFileURL: URL {
        library.libraryURL.appendingPathComponent("batch-queue.json")
    }

    func saveBatchQueueSnapshot() {
        let restorable: Set<BatchJob.Status> = [.pending, .transcribing, .failed]
        // A finished job lets go of its transcript once its entry holds it, so one that still has its own isn't saved yet.
        let queued = batchJobs.filter {
            batchReruns[$0.id] == nil && (restorable.contains($0.status) || ($0.status == .done && $0.transcript != nil))
        }
        var saved = (queued + deferredJobs).map { job in
            let choices = batchJobChoices[job.id]
            return SavedQueueJob(
                url: job.url, tracks: job.tracks, model: batchConversations[job.id]?.model ?? job.model,
                language: job.tracks == nil ? choices?.language : batchConversations[job.id]?.language,
                title: batchConversations[job.id]?.title ?? job.title, service: batchJobServices[job.id],
                exportFormats: choices?.exportFormats?.map(\.rawValue), exportFolder: choices?.exportFolder,
                queued: job.url.isWebLink ? true : nil, folder: job.folderID
            )
        }
        saved += deferredArrivals.map { url in
            var row = SavedQueueJob(url: url)
            row.folder = intakeFolders[Self.intakeKey(url)] ?? (row.waitsInLine ? nil : queueDefaultFolder)
            return row
        }
        saved += deferredLinks.compactMap { link in
            var row = SavedQueueJob(link: link)
            row?.folder = intakeFolders[link.address]
            return row
        }
        guard saved != lastSavedBatchQueue else { return }
        lastSavedBatchQueue = saved
        if saved.isEmpty {
            try? FileManager.default.removeItem(at: batchQueueFileURL)
        } else if let data = try? Self.batchQueueEncoder.encode(saved) {
            try? data.write(to: batchQueueFileURL, options: .atomic)
        }
    }

    /// A queue file from before conversations were saved holds nothing but the files' URLs.
    private func decodeBatchQueue(_ data: Data) -> [SavedQueueJob]? {
        if let saved = try? Self.batchQueueDecoder.decode([SavedQueueJob].self, from: data) { return saved }
        return (try? Self.batchQueueDecoder.decode([URL].self, from: data))?.map { SavedQueueJob(url: $0) }
    }

    /// Rebuilds a queue that a quit interrupted: jobs, and files that waited behind a run or a take, come back pending under Activity and wait for Resume.
    /// A link that waited outside the queue, subtitles and a project go back in line.
    func restoreBatchQueue() {
        guard features.isEnabled(.batch) else { return }
        guard batchJobs.isEmpty,
              let data = try? Data(contentsOf: batchQueueFileURL),
              let saved = decodeBatchQueue(data),
              !saved.isEmpty
        else { return }
        lastSavedBatchQueue = saved
        let jobs = saved.filter { !$0.waitsInLine }.map { saved -> BatchJob in
            guard let tracks = saved.tracks else {
                let job = BatchJob(url: saved.url, folderID: saved.folder, model: saved.model, title: saved.title)
                if let service = saved.service { batchJobServices[job.id] = service }
                if let choices = saved.choices { batchJobChoices[job.id] = choices }
                return job
            }
            let id = UUID()
            batchConversations[id] = ConversationRun(
                model: saved.model ?? settings.selectedModel, language: saved.model == nil ? settings.selectedLanguage : saved.language,
                title: saved.title ?? saved.url.deletingPathExtension().lastPathComponent
            )
            let mixdown = Self.conversationMixdownURL(fileName: saved.url.lastPathComponent, folder: id, in: conversationScratchRoot)
            return BatchJob(id: id, url: mixdown, folderID: saved.folder, tracks: tracks)
        }
        batchJobs = jobs
        heldBatchJobIDs = Set(batchJobs.map(\.id))
        selectedBatchJobID = batchJobs.first?.id
        let inLine = saved.filter(\.waitsInLine)
        // Before the lines fill: each change to one writes the queue file again.
        for row in inLine { intakeFolders[Self.intakeKey(row.url)] = row.folder }
        deferredLinks += inLine.compactMap(\.link)
        deferredArrivals += inLine.filter { $0.link == nil }.map(\.url)
    }

    /// What a quit left in line goes at launch, once the recovery offer, whose run would cut it off, is answered.
    func startRestoredArrivals() {
        if !deferredLinks.isEmpty || !deferredArrivals.isEmpty { foregroundLetGo() }
    }

    var canPauseBatchQueue: Bool {
        !batchQueuePaused && batchHasWork
    }

    /// The running job finishes; the next job, and the next watched-folder file, wait for Resume Queue.
    func pauseBatchQueue() {
        batchQueuePaused = true
    }

    /// Held jobs stay held: Resume Queue only undoes Pause Queue.
    func resumeBatchQueue() {
        guard batchQueuePaused else { return }
        batchQueuePaused = false
        if batchTask == nil, !batchIsRunning { resumeWaitingBatchJobs() }
        pumpWatchedLane()
    }

    /// Transcribe on a watched folder's notification: the files it names stop waiting for Resume, and the others stay held.
    func transcribeWaitingFiles(_ urls: [URL]) {
        let named = Set(urls.map(\.standardizedFileURL.path))
        let released = batchJobs.filter { $0.status == .pending && named.contains($0.url.standardizedFileURL.path) }.map(\.id)
        guard !released.isEmpty else { return }
        heldBatchJobIDs.subtract(released)
        if batchTask == nil, !batchIsRunning { resumeWaitingBatchJobs() }
    }

    var canResumeBatch: Bool {
        batchTask == nil && !batchIsRunning && !batchBuckets.rows(.pending).isEmpty
    }

    func resumePendingBatchJobs() {
        guard canResumeBatch else { return }
        heldBatchJobIDs = []
        runBatchTask(jobs: batchJobs.filter { $0.status == .pending })
    }

    func cancelBatchJob(_ id: BatchJob.ID) {
        guard let idx = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        let job = batchJobs[idx]
        // A finished conversation's landing is still moving its mix into the entry, and removes the folder itself.
        if job.status != .done { discardConversationFolder(of: job) }
        switch job.status {
        case .transcribing:
            stopBatchRun()
            mutateBatchJob(id) { $0.status = .cancelled }
            resumeWaitingBatchJobs()
        case .pending, .done, .failed, .cancelled:
            batchJobs.remove(at: idx)
            if selectedBatchJobID == id { selectedBatchJobID = batchJobs.first?.id }
        }
    }

    func presentBatchOpenPanel() {
        Task { [weak self] in
            guard let self else { return }
            let urls = await filePicker.chooseInputFiles(
                allowedTypes: MediaFileKind.openPanelTypes, allowsMultiple: true,
                message: String(localized: "Select audio or video files to transcribe.")
            )
            guard !urls.isEmpty else { return }
            importBatchFiles(urls)
            offerConversation(for: urls)
        }
    }

    private func isCancelled(_ id: BatchJob.ID) -> Bool {
        batchJobs.first(where: { $0.id == id })?.status == .cancelled
    }

    func mutateBatchJob(_ id: BatchJob.ID, _ change: (inout BatchJob) -> Void) {
        guard let idx = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        change(&batchJobs[idx])
    }

    /// A file that hasn't run yet, or that failed and waits for Retry; a re-run keeps its entry's model and a conversation its own.
    func batchJobCanChangeModel(_ id: BatchJob.ID) -> Bool {
        guard let job = batchJobs.first(where: { $0.id == id }), job.tracks == nil, batchReruns[id] == nil else { return false }
        return job.status == .pending || job.status == .failed || job.status == .cancelled
    }

    /// nil puts the files back on the default model. Either way they run on this Mac from then on.
    func setBatchJobsModel(_ ids: Set<BatchJob.ID>, to modelID: String?) {
        for id in ids where batchJobCanChangeModel(id) {
            mutateBatchJob(id) { $0.model = modelID }
            batchJobServices[id] = nil
        }
        saveBatchQueueSnapshot()
    }

    /// The service a queued file's audio goes to, by name; nil while it runs on this Mac.
    func batchJobServiceName(_ id: BatchJob.ID) -> String? {
        transcriptionService(id: batchJobServices[id])?.name
    }

    func batchJobServiceHelp(_ id: BatchJob.ID) -> String? {
        transcriptionService(id: batchJobServices[id]).map { $0.audioRouteLabel($0.name) }
    }

    /// Why waiting files set to a service will run on this Mac instead.
    var batchCloudFallbackNotice: String? {
        batchJobs.lazy.filter { $0.status == .pending }.compactMap { self.cloudFallbackNotice(forService: self.batchJobServices[$0.id]) }.first
    }

    /// The job's service while audio may go to it; a job whose service is gone or forbidden lets go of it and runs on this Mac.
    func batchCloudTarget(for id: BatchJob.ID) -> CloudTranscriptionTarget? {
        guard let service = batchJobServices[id] else { return nil }
        guard let target = cloudTarget(forService: service) else {
            batchJobServices[id] = nil
            return nil
        }
        return target
    }

    /// Marks the job's row; its transcript opens only through `openBatchJobTranscript`, where the user sees it.
    func selectBatchJob(_ id: BatchJob.ID) {
        selectedBatchJobID = id
    }

    private func showUnsavedBatchJobReplacingSelection(_ job: BatchJob, _ transcript: Transcript) {
        let pending = cancelAndDrainPendingTranscriptSave()
        showUnsavedBatchJob(job.id, transcript)
        let audio = job.url.isWebLink ? linkQueue.audio(of: job.id) : job.url
        if let audio { installPlayer(for: audio) } else { tearDownPlayer() }
        adoptLoadedMediaDuration()
        if let pending {
            Task { [library] in
                try? await library.updateTranscript(
                    pending.transcript, for: pending.id, favorites: pending.favorites, notes: pending.notes,
                    expectingContent: pending.content
                )
            }
        }
    }

    func clearBatch() {
        for job in batchJobs where job.status != .done { discardConversationFolder(of: job) }
        stopBatchRun()
        batchRunOutcomes = [:]
        batchJobs = []
        batchExports = [:]
        batchReruns = [:]
        let waiting = Set(deferredJobs.map(\.id))
        batchJobServices = batchJobServices.filter { waiting.contains($0.key) }
        batchConversations = batchConversations.filter { waiting.contains($0.key) }
        batchJobChoices = batchJobChoices.filter { waiting.contains($0.key) }
        conversationOffer = nil
        selectedBatchJobID = nil
        batchDuplicatesSkipped = 0
        batchRepeatsSkipped = 0
    }

    func cancelAllInFlightBatchJobs() {
        batchRunCancelled = true
        batchRunOutcomes = [:]
        cancelAndTrack(&batchTask)
        stopBatchRun()
        var jobs = batchJobs
        for idx in jobs.indices where jobs[idx].status == .pending || jobs[idx].status == .transcribing {
            jobs[idx].status = .cancelled
        }
        batchJobs = jobs
    }

    func retryBatchJob(_ id: BatchJob.ID) {
        retryBatchJobs([id])
    }

    /// One run for all of them: a run per job would cancel the one before it.
    func retryBatchJobs(_ ids: Set<BatchJob.ID>) {
        var retried: [BatchJob] = []
        var jobs = batchJobs
        for idx in jobs.indices where ids.contains(jobs[idx].id) {
            jobs[idx].status = .pending
            jobs[idx].error = nil
            jobs[idx].transcript = nil
            jobs[idx].entryID = nil
            jobs[idx].segmentCount = nil
            // The file may have changed since it was hashed; the add takes its own digest.
            jobs[idx].sourceDigest = nil
            // The run being replaced may still be unwinding, and its cleanup takes the folder it was given.
            if jobs[idx].tracks != nil {
                jobs[idx].url = Self.conversationMixdownURL(fileName: jobs[idx].url.lastPathComponent, folder: UUID(), in: conversationScratchRoot)
            }
            batchProgress.reset(jobs[idx].id)
            batchExports[jobs[idx].id] = nil
            retried.append(jobs[idx])
        }
        batchJobs = jobs
        // Don't tear down a live batch to retry — runBatchTask cancels the running queue and
        // strands the in-flight job. Reset to .pending; the running batch's .finished resume picks them up.
        if !batchIsRunning, !retried.isEmpty {
            runBatchTask(jobs: retried)
        }
    }

    /// Return or a double-click: one finished job opens; the failed and cancelled ones run again.
    func openOrRetryBatchJobs(_ ids: Set<BatchJob.ID>) {
        let jobs = batchJobs.filter { ids.contains($0.id) }
        if jobs.count == 1, let job = jobs.first, job.status == .done {
            openBatchJobTranscript(job.id)
            return
        }
        retryBatchJobs(Set(jobs.filter { $0.status == .failed || $0.status == .cancelled }.map(\.id)))
    }

    /// The running job goes last: cancelling it starts the jobs still waiting, and the ones going too must be gone by then.
    func deleteBatchJobs(_ ids: Set<BatchJob.ID>) {
        let jobs = batchJobs.filter { ids.contains($0.id) }
        for job in jobs where job.status != .transcribing { cancelBatchJob(job.id) }
        for job in jobs where job.status == .transcribing { cancelBatchJob(job.id) }
    }

    func clearFinishedBatchJobs() {
        batchJobs.removeAll { $0.status == .done || $0.status == .cancelled || $0.status == .failed }
        let kept = Set(batchJobs.map(\.id))
        batchExports = batchExports.filter { kept.contains($0.key) }
        let waiting = Set(deferredJobs.map(\.id))
        batchJobServices = batchJobServices.filter { kept.contains($0.key) || waiting.contains($0.key) }
        batchJobChoices = batchJobChoices.filter { kept.contains($0.key) || waiting.contains($0.key) }
        if let selected = selectedBatchJobID, !batchJobs.contains(where: { $0.id == selected }) {
            selectedBatchJobID = batchJobs.first?.id
        }
    }

    /// Shows a finished job on the transcript route: its entry, or its own copy while the add is in flight; returns the entry's load.
    @discardableResult
    func openBatchJobTranscript(_ id: BatchJob.ID) -> Task<Transcript, any Error>? {
        guard let job = batchJobs.first(where: { $0.id == id }) else { return nil }
        if let entryID = job.entryID {
            selectedBatchJobID = id
            return loadEntry(entryID)
        }
        if let t = job.transcript {
            selectedBatchJobID = id
            leaveFailedPhase()
            showUnsavedBatchJobReplacingSelection(job, t)
            phase = .ready
            route = .transcript
        }
        return nil
    }

    func reorderPendingBatchJobs(from source: IndexSet, to destination: Int) {
        let pendingIndices = batchJobs.indices.filter { batchJobs[$0].status == .pending }
        guard !pendingIndices.isEmpty else { return }
        var pending = pendingIndices.map { batchJobs[$0] }
        pending.move(fromOffsets: source, toOffset: destination)
        var jobs = batchJobs
        for (pendingPosition, originalIndex) in pendingIndices.enumerated() {
            jobs[originalIndex] = pending[pendingPosition]
        }
        batchJobs = jobs
    }

    func moveBatchJobToTop(_ id: BatchJob.ID) {
        guard let idx = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        guard batchJobs[idx].status == .pending else { return }
        let firstPending = batchJobs.firstIndex(where: { $0.status == .pending }) ?? idx
        if idx != firstPending {
            let job = batchJobs.remove(at: idx)
            batchJobs.insert(job, at: firstPending)
        }
    }

    /// The waiting ones among `ids` go first, in the order they already had; the running job and the finished ones stay where they are.
    func moveBatchJobsToTop(_ ids: Set<BatchJob.ID>) {
        let moving = batchJobs.filter { ids.contains($0.id) && $0.status == .pending }
        guard let firstPending = batchJobs.firstIndex(where: { $0.status == .pending }), !moving.isEmpty else { return }
        let movingIDs = Set(moving.map(\.id))
        var jobs = batchJobs
        jobs.removeAll { movingIDs.contains($0.id) }
        jobs.insert(contentsOf: moving, at: firstPending)
        guard jobs.map(\.id) != batchJobs.map(\.id) else { return }
        batchJobs = jobs
    }

    func moveBatchJob(_ id: BatchJob.ID, before targetID: BatchJob.ID) {
        guard id != targetID else { return }
        guard let sourceIdx = batchJobs.firstIndex(where: { $0.id == id }),
              batchJobs[sourceIdx].status == .pending else { return }
        let job = batchJobs.remove(at: sourceIdx)
        guard let targetIdx = batchJobs.firstIndex(where: { $0.id == targetID }) else {
            batchJobs.append(job)
            return
        }
        batchJobs.insert(job, at: targetIdx)
    }
}

/// One queued job as the queue file keeps it across a quit; a conversation keeps its tracks, model, language and title.
struct SavedQueueJob: Codable, Equatable {
    var url: URL
    var tracks: [ConversationTrack]?
    var model: String?
    /// A conversation's language, nil for Auto; a file queued with its own choices keeps its language here, "" for Auto.
    var language: String?
    var title: String?
    /// The online service the file was set to, by its id in AI Services.
    var service: UUID?
    var exportFormats: [String]?
    var exportFolder: URL?
    /// A link whose captions were asked for, not its audio.
    var captions: Bool?
    /// A link that is a job in the Queue, not one waiting outside it.
    var queued: Bool?
    /// The library folder its transcript lands in.
    var folder: UUID?

    /// The choices a file was queued with; the model goes back on the job itself.
    var choices: BatchJobChoices? {
        guard tracks == nil, language != nil || exportFormats != nil || exportFolder != nil else { return nil }
        return BatchJobChoices(
            language: language, exportFormats: exportFormats?.compactMap(ExportFormat.init(rawValue:)), exportFolder: exportFolder
        )
    }
}

extension SavedQueueJob {
    init?(link: AppModel.DeferredLink) {
        guard let url = URL(string: link.address) else { return nil }
        self.init(url: url)
        if case .subtitles = link { captions = true }
    }

    var link: AppModel.DeferredLink? {
        guard !url.isFileURL, queued != true else { return nil }
        return captions == true ? .subtitles(url.absoluteString) : .transcribe(url.absoluteString)
    }

    var waitsInLine: Bool {
        queued != true && (link != nil || DroppedFiles.isProject(url) || AppModel.isSubtitleImport(url))
    }
}

/// What a file queued over the automation bridge runs and exports with in place of the settings; a nil field keeps the setting.
struct BatchJobChoices: Equatable, Sendable {
    /// A language code, or "" for Auto.
    var language: String?
    var model: String?
    var exportFormats: [ExportFormat]?
    var exportFolder: URL?

    var languageForRun: String? {
        language.flatMap { $0.isEmpty ? nil : $0 }
    }
}
