import Foundation
import ParolaCore

extension AppModel {

    enum DropHalf: String, CaseIterable, Sendable {
        case now
        case queue
    }

    var dropZonePlan: DroppedFiles.ZonePlan {
        // The chat composer is a nested drop target: it wins the drop, so the overlay must not claim it.
        guard let payload = dropDragPayload, !dragOverComposer, dragOverFolder == nil else { return .none }
        let linksWait: Bool = if case .links = payload { linkArrivalsDeferred } else { false }
        return DroppedFiles.plan(
            for: payload,
            batchEnabled: features.isEnabled(.batch),
            youtubeEnabled: features.isEnabled(.youtube),
            arrivalsDeferred: takeIsRunning || linksWait
        )
    }

    /// A drag of files Parola can't open: the overlay says so, and the drop is refused.
    var dropShowsUnsupported: Bool { dropDragPayload == .unsupported && !dragOverComposer && dragOverFolder == nil }

    /// Above this many files from one drop, nothing is queued until the user says so.
    static let largeDropLimit = 200

    /// A drop over `largeDropLimit` files, waiting on the alert that asks whether to take it.
    struct PendingLargeDrop {
        let count: Int
        let deliver: @MainActor () -> Void
    }

    /// A drop on the window lands in the folder the page is, unless a folder row took it and says which.
    @discardableResult
    func drop(_ urls: [URL], on half: DropHalf, into folder: UUID? = nil) -> Task<Void, Never> {
        let folder = folder ?? windowIntakeFolder
        return receive(urls) { [weak self] files in
            self?.noteIntake(files, folder: folder)
            switch half {
            case .now: self?.transcribeNow(urls: files)
            case .queue: self?.addToQueue(urls: files)
            }
        }
    }

    /// Files let go on a folder row: the Transcribe Now half, filed in that folder once it lands.
    @discardableResult
    func dropFiles(_ urls: [URL], into folderID: UUID) -> Task<Void, Never> {
        drop(urls, on: .now, into: folderID)
    }

    /// Walks any folders off the main thread, then hands on what they hold as if those files had been dropped.
    @discardableResult
    func receive(_ urls: [URL], deliver: @escaping @MainActor ([URL]) -> Void) -> Task<Void, Never> {
        let hasFFmpeg = hasFFmpeg
        return Task { [weak self] in
            let classification = await DroppedFiles.classifyOffMain(urls, hasFFmpeg: hasFFmpeg)
            guard let self else { return }
            noteRefusals(classification.refused)
            let found = classification.all
            guard found.count > Self.largeDropLimit else {
                deliver(found)
                return
            }
            // A second large drop joins the one still waiting, so one answer covers both.
            let waiting = pendingLargeDrop
            pendingLargeDrop = PendingLargeDrop(count: (waiting?.count ?? 0) + found.count) {
                waiting?.deliver()
                deliver(found)
            }
        }
    }

    /// Files a script hands to the queue go in the way the Add to Queue half takes them: what isn't media is refused, and what the library holds is skipped. Returns the refused ones.
    @discardableResult
    func queueFiles(_ urls: [URL], choices: BatchJobChoices? = nil) -> Task<[DroppedFiles.Refusal], Never> {
        let hasFFmpeg = hasFFmpeg
        return Task { [weak self] in
            let classification = await DroppedFiles.classifyOffMain(urls, hasFFmpeg: hasFFmpeg)
            guard let self else { return [] }
            noteRefusals(classification.refused)
            addToQueue(urls: classification.all, choices: choices)
            await awaitBatchImport()
            return classification.refused
        }
    }

    func noteRefusals(_ refused: [DroppedFiles.Refusal]) {
        guard !refused.isEmpty else { return }
        let covered = exportNotice
        exportNotice = ExportNotice(
            message: String(localized: "Parola skipped \(refused.count) items"),
            failures: refused.map { ExportNotice.Failure(name: $0.url.lastPathComponent, reason: $0.reasonText) },
            folder: nil,
            tone: .failure
        )
        keepCovered(covered, take: nil)
    }

    /// Several files opened at once, waiting on the alert that asks whether to queue them or start the first.
    struct PendingSeveralFiles: Equatable {
        var files: [URL]
        var repeated: Int
    }

    /// Files opened while the question is up join it, so one answer covers them all.
    func askAboutSeveralFiles(_ files: [URL], repeated: Int) {
        guard var pending = pendingSeveralFiles else {
            pendingSeveralFiles = PendingSeveralFiles(files: files, repeated: repeated)
            return
        }
        pending.files += files.filter { !pending.files.contains($0) }
        pending.repeated += repeated
        pendingSeveralFiles = pending
    }

    func answerSeveralFiles(_ half: DropHalf) {
        guard let pending = pendingSeveralFiles else { return }
        pendingSeveralFiles = nil
        takeIncomingMedia(pending.files, repeated: pending.repeated, translateOverride: nil, answer: half)
    }

    func cancelSeveralFiles() {
        guard let pending = pendingSeveralFiles else { return }
        pendingSeveralFiles = nil
        for url in pending.files { _ = takeIntakeFolder(for: url) }
        foregroundLetGo()
    }

    /// The question's second line: what each answer does, and what the queue writes beside each file.
    var severalFilesMessage: String {
        let formats = batchExportPresets.map { $0.spec.format.fileExtension.uppercased() }
        var seen = Set<String>()
        let list = formats.filter { seen.insert($0).inserted }.joined(separator: ", ")
        let base = String(localized: "Transcribe Now opens the first one; the others wait their turn in the queue.")
        guard !list.isEmpty else { return base }
        return base + " " + String(localized: "The queue writes \(list) next to each file.")
    }

    func confirmLargeDrop() {
        let pending = pendingLargeDrop
        pendingLargeDrop = nil
        pending?.deliver()
    }

    func cancelLargeDrop() {
        pendingLargeDrop = nil
    }

    /// The Transcribe Now half: the first media file starts, the rest wait their turn rather
    /// than cancelling it — the same rule watched-folder arrivals follow.
    func transcribeNow(urls: [URL]) {
        let files = DroppedFiles.classify(urls, hasFFmpeg: hasFFmpeg)
        guard !files.isEmpty else { return }
        for url in files.subtitles { importSubtitle(fileURL: url) }
        guard !files.media.isEmpty else {
            takeLinks(files.links, behindMedia: false)
            for project in files.projects {
                Task { [weak self] in await self?.openProjectDocument(at: project) }
            }
            return
        }
        defer { takeLinks(files.links, behindMedia: true) }
        if batchIsRunning {
            importBatchFiles(files.media, repeated: files.repeatedMedia)
            offerConversation(for: files.media)
            showBatchActivity()
            return
        }
        // The take's Stage stays up; the files wait for it.
        guard !takeIsRunning else {
            deferredArrivals.append(contentsOf: files.media)
            noteRunWaitsForTake()
            return
        }
        // A take's transcription keeps its Stage up the same way, with the files behind its run.
        guard takeRun == nil else {
            deferredArrivals.append(contentsOf: files.media)
            noteArrivalWaitsForRun()
            return
        }
        leaveFailedPhase()
        route = .transcript
        guard !transcribeTaskRunning else {
            deferredArrivals.append(contentsOf: files.media)
            noteArrivalWaitsForRun()
            return
        }
        transcribe(fileURL: files.media[0])
        deferredArrivals.append(contentsOf: files.media.dropFirst())
        noteRepeatedMedia(files.repeatedMedia)
    }

    /// The Add to Queue half. A gated build has no queue to add to, so the files still get
    /// transcribed rather than landing on a failure pane.
    func addToQueue(urls: [URL], choices: BatchJobChoices? = nil) {
        let files = DroppedFiles.classify(urls, hasFFmpeg: hasFFmpeg)
        guard !files.isEmpty else { return }
        for url in files.subtitles { importSubtitle(fileURL: url) }
        guard !files.media.isEmpty else {
            takeLinks(files.links, behindMedia: false)
            for project in files.projects {
                Task { [weak self] in await self?.openProjectDocument(at: project) }
            }
            return
        }
        defer { takeLinks(files.links, behindMedia: true) }
        guard features.isEnabled(.batch) else {
            transcribeNow(urls: files.media)
            return
        }
        importBatchFiles(files.media, repeated: files.repeatedMedia, choices: choices)
        // Combined into one conversation, the files would lose the choices they came with.
        if choices == nil { offerConversation(for: files.media) }
        if !batchJobs.isEmpty { showBatchActivity() }
    }

    /// Every link a drop carries is taken: several go to the Queue, one alone starts, and one beside media waits for it.
    /// Without the Queue they run one behind the other, and only the first is checked against the library.
    /// Called once the media is on its way, so links that start the Queue don't start ahead of a file's own run.
    func takeLinks(_ links: [URL], behindMedia: Bool) {
        if links.count > 1, features.isEnabled(.youtube), features.isEnabled(.batch) {
            queueLinks(links, besideMedia: behindMedia)
            return
        }
        var waiting = links[...]
        var answered = false
        if !behindMedia, let first = waiting.popFirst() {
            if features.isEnabled(.youtube), let existing = libraryEntries(madeFrom: first).first {
                answered = answerKnownLink(first, existing: existing)
            }
            if !answered, transcribeYouTube(urlString: first.absoluteString) == .rejected { return }
        } else if !features.isEnabled(.youtube) {
            return
        }
        deferredLinks.append(contentsOf: waiting.map { .transcribe($0.absoluteString) })
        if answered { foregroundLetGo() }
    }

    /// As the link sheet queues them: the ones Parola already has are left out, unless the setting runs them again.
    private func queueLinks(_ links: [URL], besideMedia: Bool) {
        let folder = links.compactMap { takeIntakeFolder(for: $0) }.first
        var seen = settings.duplicateImportPolicy.batchSkipsDuplicates ? linkQueue.knownPages() : []
        let fresh = links.filter { seen.insert(SourceLink.key(for: $0) ?? $0.absoluteString).inserted }
        if !besideMedia { (batchDuplicatesSkipped, batchRepeatsSkipped) = (0, 0) }
        batchRepeatsSkipped += links.count - fresh.count
        linkQueue.add(fresh.map { LinkPlaylist.Video(url: $0) }, into: folder)
        if fresh.isEmpty { showBatchActivity() }
    }

    /// A link the library already has follows the setting for a file it already has; false means to run it again.
    private func answerKnownLink(_ link: URL, existing: LibraryEntry) -> Bool {
        switch settings.duplicateImportPolicy {
        case .transcribeAgain:
            return false
        case .openExisting:
            _ = loadEntry(existing.id)
            return true
        case .alwaysAsk:
            openLinkSheet(prefill: link)
            return true
        }
    }

    /// Finder hands Open With one URL per callback, so a three-file selection arrives as three
    /// calls; collecting them makes it behave like the same three files dropped on the window.
    func collectOpenedFile(_ url: URL) {
        pendingOpenedFiles.append(url)
        openedFilesFlushTask?.cancel()
        openedFilesFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.openedFilesFlushTask = nil
            self.flushOpenedFiles()
        }
    }

    @discardableResult
    func flushOpenedFiles() -> Task<Void, Never>? {
        let urls = pendingOpenedFiles
        pendingOpenedFiles = []
        guard !urls.isEmpty else { return nil }
        return receive(urls) { [weak self] in self?.handleIncomingFiles($0) }
    }
}

extension DroppedFiles.Refusal {

    var reasonText: String {
        switch reason {
        case .notMedia: String(localized: "It isn't an audio or video file.")
        case .unreadableType: FailureText.reason(FixedFailureText.fileTypeNotReadable)
        case .transportStreamOrCode: String(localized: "Parola reads .ts files as code. To transcribe a video, rename it to .m2ts.")
        case .emptyFolder: String(localized: "It has no audio or video files.")
        case .needsFFmpeg: FailureText.reason(FixedFailureText.fileNeedsFFmpeg)
        }
    }
}
