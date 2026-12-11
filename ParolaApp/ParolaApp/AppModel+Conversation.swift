import Foundation
import ParolaCore

/// The Multi-Track sheet's state: one row per track, in the order they run.
struct ConversationDraft: Identifiable, Equatable {
    struct Row: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        var speaker: String
        /// The file through its links once that is read off the main thread, its path as written until then.
        var file: String

        init(url: URL, file: String? = nil) {
            self.url = url
            speaker = ConversationTrack(url: url).speaker
            self.file = file ?? url.standardizedFileURL.path
        }
    }

    let id = UUID()
    var rows: [Row] {
        didSet { problem = Self.problem(of: rows) }
    }
    /// Whether the sheet came from the Queue's offer, whose separate runs of these files the conversation replaces.
    var replacesQueuedFiles = false
    /// Transcribe was pressed and the title is still being read from the files' disk.
    var isStarting = false
    /// A read of the files' disk ran out of time; the sheet says so until a later one answers.
    var filesDidNotAnswer = false
    /// What keeps Transcribe off, worked out once per change to the rows rather than on every redraw.
    private(set) var problem: ConversationTracks.Problem?

    init(files: [URL], replacesQueuedFiles: Bool = false) {
        rows = files.map { Row(url: $0) }
        self.replacesQueuedFiles = replacesQueuedFiles
        problem = Self.problem(of: rows)
    }

    var tracks: [ConversationTrack] { Self.tracks(of: rows) }

    mutating func add(_ files: [URL], resolved: [String]) {
        let known = Set(rows.map(\.url.standardizedFileURL))
        rows += zip(files, resolved).filter { !known.contains($0.0.standardizedFileURL) }.map { Row(url: $0.0, file: $0.1) }
    }

    private static func tracks(of rows: [Row]) -> [ConversationTrack] {
        rows.map { ConversationTrack(url: $0.url, speaker: $0.speaker.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func problem(of rows: [Row]) -> ConversationTracks.Problem? {
        ConversationTracks.problem(in: tracks(of: rows), files: rows.map(\.file))
    }
}

/// The sheet's reads of its files' disk, which a test holds to stand for a disk that stopped answering.
struct ConversationFileReads: Sendable {
    var links: @Sendable ([URL]) -> [String] = ConversationTracks.resolvedFiles(of:)
    var title: @Sendable ([URL]) -> String = ConversationTracks.title(for:)
}

/// The model and language a queued conversation runs with, and the title its entry takes.
struct ConversationRun: Equatable {
    let model: String
    let language: String?
    let title: String
}

extension AppModel {

    /// File ▸ New Multi-Track Transcript…, or the Queue's offer with the files it holds.
    func presentConversationSheet(files: [URL] = [], replacesQueuedFiles: Bool = false) {
        guard features.isEnabled(.batch) else { return }
        let draft = ConversationDraft(files: files, replacesQueuedFiles: replacesQueuedFiles)
        conversationDraft = draft
        guard !files.isEmpty else { return }
        let links = conversationFileReads.links
        let deadline = fileReadDeadline
        conversationFilesRead = Task { [weak self] in
            let read = await BoundedFileRead.run(deadline: deadline) { links(files) }
            guard let self, var current = conversationDraft, current.id == draft.id else { return }
            guard case .done(let resolved) = read else {
                conversationDraft?.filesDidNotAnswer = true
                return
            }
            var rows = current.rows
            for index in rows.indices {
                if let found = files.firstIndex(of: rows[index].url) { rows[index].file = resolved[found] }
            }
            current.rows = rows
            conversationDraft = current
        }
    }

    func closeConversationSheet() {
        conversationDraft = nil
    }

    /// The files of an intake that queued two or more, while enough of them are still in the queue to combine.
    var offeredConversationFiles: [URL]? {
        guard let offer = conversationOffer else { return nil }
        let queued = Set(batchJobs.lazy.filter { $0.tracks == nil && ($0.status == .pending || $0.status == .transcribing) }.map(\.url))
        let files = offer.filter(queued.contains)
        return ConversationTracks.allowed.contains(files.count) ? files : nil
    }

    /// Several files went to the queue at once: the Queue offers to make them one conversation instead.
    func offerConversation(for media: [URL]) {
        guard features.isEnabled(.batch), ConversationTracks.allowed.contains(media.count) else { return }
        conversationOffer = media
    }

    func combineOfferedFiles() {
        guard let files = offeredConversationFiles else { return }
        presentConversationSheet(files: files, replacesQueuedFiles: true)
    }

    func addConversationFiles() {
        Task { [weak self] in
            guard let self else { return }
            let urls = await filePicker.chooseInputFiles(
                allowedTypes: MediaFileKind.openPanelTypes, allowsMultiple: true,
                message: String(localized: "Choose one audio or video file per speaker.")
            )
            guard !urls.isEmpty else { return }
            let hasFFmpeg = hasFFmpeg
            let links = conversationFileReads.links
            let read = await BoundedFileRead.run(deadline: fileReadDeadline) { () -> (media: [URL], files: [String]) in
                let media = DroppedFiles.classify(urls, hasFFmpeg: hasFFmpeg).media
                return (media, links(media))
            }
            guard case .done(let picked) = read else {
                conversationDraft?.filesDidNotAnswer = true
                return
            }
            conversationDraft?.filesDidNotAnswer = false
            conversationDraft?.add(picked.media, resolved: picked.files)
        }
    }

    /// One queued job for the whole conversation, with the sheet's model and language; the sheet stays until the files' disk answers.
    @discardableResult
    func startConversation() async -> BatchJob? {
        guard let draft = conversationDraft, draft.problem == nil, !draft.isStarting else { return nil }
        conversationDraft?.isStarting = true
        let tracks = draft.tracks
        let urls = tracks.map(\.url)
        let model = settings.selectedModel
        let language = settings.selectedLanguage
        let folderID = windowIntakeFolder ?? queueDefaultFolder
        let readTitle = conversationFileReads.title
        let read = await BoundedFileRead.run(deadline: fileReadDeadline) { readTitle(urls) }
        guard conversationDraft?.id == draft.id else { return nil }
        conversationDraft?.isStarting = false
        guard case .done(let title) = read else {
            conversationDraft?.filesDidNotAnswer = true
            return nil
        }
        // The sheet's own link read may have landed meanwhile and found the same file twice.
        guard conversationDraft?.problem == nil else { return nil }
        conversationDraft = nil
        let id = UUID()
        let mixdown = Self.conversationMixdownURL(title: title, folder: id, in: conversationScratchRoot)
        let job = BatchJob(id: id, url: mixdown, folderID: folderID, tracks: tracks)
        batchConversations[job.id] = ConversationRun(model: model, language: language, title: title)
        if draft.replacesQueuedFiles {
            conversationOffer = nil
            takeOffQueue(Set(tracks.map(\.url)))
        }
        addBatchJobs([job])
        return job
    }

    /// The separate runs of a conversation's files that haven't landed: the waiting ones go, a running one is cancelled.
    private func takeOffQueue(_ files: Set<URL>) {
        let separate = batchJobs.filter {
            $0.tracks == nil && batchReruns[$0.id] == nil && files.contains($0.url) && ($0.status == .pending || $0.status == .transcribing)
        }
        deleteBatchJobs(Set(separate.map(\.id)))
    }

    /// Where a conversation's mix is written while it runs: a folder of its own, which goes once the entry holds the file.
    nonisolated static func conversationMixdownURL(title: String, folder: UUID, in root: URL) -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return conversationMixdownURL(fileName: (name.isEmpty || name.hasPrefix(".") ? "Conversation" : name) + ".m4a", folder: folder, in: root)
    }

    nonisolated static func conversationMixdownURL(fileName: String, folder: UUID, in root: URL) -> URL {
        root.appendingPathComponent(ConversationScratch.appPrefix + folder.uuidString, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Only a normal launch that owns the app's state sweeps: a sandbox or a test host shares the temporary folder with the real app.
    nonisolated static func sweepsConversationScratch(_ bootstrap: AppBootstrap) -> Bool {
        bootstrap.mode == .normal && !bootstrap.sideEffects.isEmpty
    }

    /// At launch: what a quit or a crash left behind of a conversation's mix. A queued job's folder stays, and so does one a run holds, in any process.
    func sweepConversationScratch() async {
        let keeping = Set((batchJobs + deferredJobs).filter { $0.tracks != nil }.map { $0.url.deletingLastPathComponent().lastPathComponent })
        await ConversationScratch.sweep(in: conversationScratchRoot, prefix: ConversationScratch.appPrefix, keeping: keeping)
    }

    /// The scratch folder of a conversation job that ended or left the queue; a landing that still needs its mix removes it itself.
    func discardConversationFolder(of job: BatchJob) {
        guard job.tracks != nil else { return }
        let folder = job.url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(ConversationScratch.appPrefix) else { return }
        Task { _ = try? await OffMain.io { try FileManager.default.removeItem(at: folder) } }
    }

    func discardConversationFolder(_ id: BatchJob.ID) {
        if let job = batchJobs.first(where: { $0.id == id }) { discardConversationFolder(of: job) }
    }

    /// Move Up and Move Down, for VoiceOver, which can't drag a row.
    func moveConversationTrack(_ id: ConversationDraft.Row.ID, by offset: Int) {
        guard var draft = conversationDraft, let index = draft.rows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard draft.rows.indices.contains(target) else { return }
        draft.rows.swapAt(index, target)
        conversationDraft = draft
    }

    /// A conversation job's options: the sheet's model and language, and no speaker detection, since every file is one speaker.
    func conversationInput(for job: BatchJob, options: TranscriptionOptions) -> BatchJobInput {
        var options = options
        if let run = batchConversations[job.id] {
            options.model = run.model
            options.language = run.language
        }
        options.diarize = false
        options.expectedSpeakers = nil
        return BatchJobInput(source: job.url, options: options)
    }

    /// The mix moved into the entry's bundle when the save landed; its folder goes either way.
    func discardConversationScratch(after saving: Task<LibraryEntry, any Error>, of job: BatchJob) {
        let folder = job.url.deletingLastPathComponent()
        conversationScratchCleanup = Task {
            _ = try? await saving.value
            _ = try? await OffMain.io { try FileManager.default.removeItem(at: folder) }
        }
    }

    nonisolated static func conversationFilesDidNotAnswerText(bundle: Bundle = .main) -> String {
        String(localized: "The disk with these files isn't answering. Check that it's connected, then try again.", bundle: bundle)
    }

    /// Why the sheet's Transcribe is off, in the words it shows under the rows.
    nonisolated static func conversationProblemText(_ problem: ConversationTracks.Problem, bundle: Bundle = .main) -> String {
        switch problem {
        case .tooFew: String(localized: "Add at least two files, one per speaker.", bundle: bundle)
        case .tooMany: String(localized: "A conversation takes up to eight files.", bundle: bundle)
        case .unnamed: String(localized: "Give every track a speaker name.", bundle: bundle)
        case .sameName(let name): String(localized: "Two tracks are named \(name). Give each speaker a different name.", bundle: bundle)
        case .sameFile: String(localized: "The same file is in two tracks. Remove one of them.", bundle: bundle)
        }
    }
}
