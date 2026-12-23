import Foundation
import ParolaCore

/// What links in the Queue use of the app.
@MainActor
protocol LinkQueueHost: AnyObject {
    // The Queue
    var batchJobs: [BatchJob] { get }
    var deferredJobs: [BatchJob] { get }
    var batchProgress: BatchProgressBoard { get }
    var batchJobServices: [BatchJob.ID: UUID] { get set }
    var queueDefaultFolder: UUID? { get }
    func addBatchJobs(_ jobs: [BatchJob], showsActivity: Bool)
    func mutateBatchJob(_ id: BatchJob.ID, _ change: (inout BatchJob) -> Void)
    // Links
    var linkFetcher: any LinkFetcher { get }
    var linkTools: LinkToolsController { get }
    var deferredLinks: [AppModel.DeferredLink] { get }
    var fileTranscriptionService: AIServiceConfig? { get }
    func noteIntake(link: String, folder: UUID?)
    @discardableResult func transcribeYouTube(urlString: String) -> AppModel.LinkHandoff
    // The library
    var libraryEntries: [LibraryEntry] { get }
}

extension AppModel: LinkQueueHost {}

/// Several links as jobs in the Queue: each one downloads as its turn comes, runs as a file does, and lands as a link does.
@MainActor
final class LinkQueue {
    /// What the link sheet opens with.
    var prefill: [URL] = []

    private struct Download {
        let link: URL
        let media: FetchedMedia
        /// The entry being saved takes the file, so nothing else may remove it.
        var isLanding = false
    }

    private var downloads: [BatchJob.ID: Download] = [:]
    private let features: FeatureSet
    private weak var host: (any LinkQueueHost)?

    init(features: FeatureSet) {
        self.features = features
    }

    func connect(to host: any LinkQueueHost) {
        self.host = host
    }

    func takePrefill() -> [URL] {
        defer { prefill = [] }
        return prefill
    }

    // MARK: - Into the Queue

    /// Queues the links in the order given. A build without the Queue runs them one behind the other, as dropped links do.
    func add(_ videos: [LinkPlaylist.Video], into folder: UUID?) {
        guard let host, features.isEnabled(.youtube), !videos.isEmpty else { return }
        guard features.isEnabled(.batch) else {
            for video in videos {
                host.noteIntake(link: video.url.absoluteString, folder: folder)
                host.transcribeYouTube(urlString: video.url.absoluteString)
            }
            return
        }
        host.linkTools.updateIfDue()
        let home = folder ?? host.queueDefaultFolder
        let jobs = videos.map { BatchJob(url: $0.url, folderID: home, title: $0.title) }
        if let service = host.fileTranscriptionService?.id {
            for job in jobs { host.batchJobServices[job.id] = service }
        }
        host.addBatchJobs(jobs, showsActivity: true)
    }

    /// The pages the library has a transcript of, or that wait or run now, by `SourceLink.key`.
    func knownPages() -> Set<String> {
        guard let host else { return [] }
        let queued = (host.batchJobs.filter { $0.status == .pending || $0.status == .transcribing } + host.deferredJobs).map(\.url)
        let waiting = host.deferredLinks.compactMap { URL(string: $0.address) }
        let transcribed = host.libraryEntries.lazy.filter { $0.deletedAt == nil }.compactMap(\.sourceLink).compactMap(URL.init(string:))
        return Set((queued + waiting + transcribed).compactMap(SourceLink.key(for:)))
    }

    // MARK: - A job's run

    /// The file a link's job reads, downloaded now that its turn has come; nil for a job that has its own.
    func file(for job: BatchJob) async throws -> URL? {
        guard job.tracks == nil, job.url.isWebLink, let host else { return nil }
        discard(job.id)
        host.batchProgress.downloadBegan(job.id)
        let media = try await host.linkFetcher.fetchAudio(url: job.url) { [weak self] event in
            Task { @MainActor in self?.note(event, of: job.id) }
        }
        // A download that finished just as it was cancelled still owns a folder.
        guard !Task.isCancelled else {
            media.discard()
            throw CancellationError()
        }
        downloads[job.id] = Download(link: job.url, media: media)
        note(.metadata(media.metadata), of: job.id)
        host.batchProgress.downloadEnded(job.id)
        return media.fileURL
    }

    private func note(_ event: LinkFetchEvent, of id: BatchJob.ID) {
        switch event {
        case .metadata(let metadata):
            guard let title = metadata.title, host?.batchJobs.first(where: { $0.id == id })?.title != title else { return }
            host?.mutateBatchJob(id) { $0.title = title }
        case .downloading(let fraction):
            if let fraction { host?.batchProgress.downloading(id, fraction: fraction) }
        case .processing:
            break
        }
    }

    /// A failed download says what yt-dlp is installed, and may need a newer one.
    func noteFailure(_ error: (any Error)?) {
        guard case ParolaError.linkDownloadFailed(let failure)? = error else { return }
        host?.linkTools.noteYtDlp(from: failure)
    }

    /// A failure every link behind this one would meet too, so the Queue waits for Resume. A site that can't be reached is only that link's.
    nonisolated static func stopsQueue(_ error: any Error) -> Bool {
        guard case ParolaError.linkDownloadFailed(let failure) = error else { return false }
        switch failure.reason {
        case .diskFull, .toolMissing, .toolFailedToStart, .botCheck: return true
        default: return false
        }
    }

    // MARK: - Its landing

    /// The page a finished job's transcript came from: the one its download resolved to, else the link.
    func page(behind id: BatchJob.ID) -> URL? {
        downloads[id].map { $0.media.metadata.webpageURL ?? $0.link }
    }

    /// Where the job's audio is while Parola still has the download.
    func audio(of id: BatchJob.ID) -> URL? {
        downloads[id]?.media.fileURL
    }

    /// A finished link's landing, under its page's title and with its download going into the entry; nil for any other job.
    func landing(of job: BatchJob, transcript: Transcript, transcribed: Bool) -> RunLanding? {
        guard let media = downloads[job.id]?.media else { return nil }
        downloads[job.id]?.isLanding = true
        return RunLanding(
            kind: .queuedLink, transcript: transcript, audioSource: media.fileURL, source: .web,
            title: media.metadata.title ?? LibraryEntryDisplay.webVideoTitle(createdAt: Date()),
            titleSource: media.metadata.title == nil ? nil : .source,
            folderID: job.folderID, consumesAudio: media.workingDirectory != nil, batchJobID: job.id, mayRemoveAudio: transcribed
        )
    }

    /// The entry holds the audio once the save ends; the download's folder goes either way.
    @discardableResult
    func discard(_ id: BatchJob.ID, after saving: Task<LibraryEntry, any Error>) -> Task<Void, Never> {
        Task { [weak self] in
            _ = try? await saving.value
            self?.downloads.removeValue(forKey: id)?.media.discard()
        }
    }

    func discard(_ id: BatchJob.ID) {
        guard let download = downloads[id], !download.isLanding else { return }
        download.media.discard()
        downloads[id] = nil
    }

    func discardDownloads() {
        for id in downloads.keys { discard(id) }
    }
}
