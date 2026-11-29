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
        conversationFilesRead = Task { [weak self] in
            guard let resolved = try? await Self.offMainIO(qos: .utility, { ConversationTracks.resolvedFiles(of: files) }),
                  let self, var current = conversationDraft, current.id == draft.id else { return }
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
            let media = await DroppedFiles.classifyOffMain(urls, hasFFmpeg: hasFFmpeg).media
            let resolved = (try? await Self.offMainIO(qos: .utility, { ConversationTracks.resolvedFiles(of: media) }))
                ?? media.map(\.standardizedFileURL.path)
            conversationDraft?.add(media, resolved: resolved)
        }
    }

    /// One queued job for the whole conversation, run with the model and language the sheet showed.
    @discardableResult
    func startConversation() async -> BatchJob? {
        guard let draft = conversationDraft, draft.problem == nil else { return nil }
        conversationDraft = nil
        let tracks = draft.tracks
        let urls = tracks.map(\.url)
        let model = selectedModel
        let language = selectedLanguage
        let folderID = windowIntakeFolder ?? queueDefaultFolder
        let title = (try? await Self.offMainIO { ConversationTracks.title(for: urls) }) ?? ConversationTrack(url: urls[0]).speaker
        let id = UUID()
        let job = BatchJob(id: id, url: Self.conversationMixdownURL(title: title, folder: id), folderID: folderID, tracks: tracks)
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
    nonisolated static func conversationMixdownURL(title: String, folder: UUID) -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return conversationMixdownURL(fileName: (name.isEmpty || name.hasPrefix(".") ? "Conversation" : name) + ".m4a", folder: folder)
    }

    nonisolated static func conversationMixdownURL(fileName: String, folder: UUID) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(conversationFolderPrefix + folder.uuidString, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    nonisolated static let conversationFolderPrefix = "parola-conversation-"

    /// A conversation's scratch folder from a run that ended without cleaning up, once ten minutes quiet; a queued job's is kept.
    nonisolated static func staleConversationFolders(in temp: URL, now: Date, keeping: Set<String>) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let listed = (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: keys)) ?? []
        return listed.filter { folder in
            guard folder.lastPathComponent.hasPrefix(conversationFolderPrefix), !keeping.contains(folder.lastPathComponent),
                  let values = try? folder.resourceValues(forKeys: Set(keys)), values.isDirectory == true else { return false }
            let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            let dates = contents.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            return (dates + [values.contentModificationDate ?? .distantPast]).max() ?? .distantPast < now.addingTimeInterval(-10 * 60)
        }
    }

    /// At launch: what a quit or a crash left behind of a conversation's mix.
    func sweepConversationScratch() {
        let keeping = Set(batchJobs.filter { $0.tracks != nil }.map { $0.url.deletingLastPathComponent().lastPathComponent })
        Task {
            _ = try? await Self.offMainIO(qos: .utility) {
                let temp = FileManager.default.temporaryDirectory
                for folder in Self.staleConversationFolders(in: temp, now: Date(), keeping: keeping) {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
    }

    /// The scratch folder of a conversation job that ended or left the queue; a landing that still needs its mix removes it itself.
    func discardConversationFolder(of job: BatchJob) {
        guard job.tracks != nil else { return }
        let folder = job.url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(Self.conversationFolderPrefix) else { return }
        Task { _ = try? await Self.offMainIO { try FileManager.default.removeItem(at: folder) } }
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
            _ = try? await Self.offMainIO { try FileManager.default.removeItem(at: folder) }
        }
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
