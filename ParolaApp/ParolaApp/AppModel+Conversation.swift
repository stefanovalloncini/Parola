import Foundation
import ParolaCore

/// The Multi-Track sheet's state: one row per track, in the order they run.
struct ConversationDraft: Identifiable, Equatable {
    struct Row: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        var speaker: String
    }

    let id = UUID()
    var rows: [Row]
    /// Whether the sheet came from the Queue's offer, whose separate runs of these files the conversation replaces.
    var replacesQueuedFiles = false

    init(files: [URL], replacesQueuedFiles: Bool = false) {
        rows = files.map { Row(url: $0, speaker: ConversationTrack(url: $0).speaker) }
        self.replacesQueuedFiles = replacesQueuedFiles
    }

    var tracks: [ConversationTrack] {
        rows.map { ConversationTrack(url: $0.url, speaker: $0.speaker.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var problem: ConversationTracks.Problem? { ConversationTracks.problem(in: tracks) }

    mutating func add(_ files: [URL]) {
        let known = Set(rows.map(\.url.standardizedFileURL))
        rows += files.filter { !known.contains($0.standardizedFileURL) }.map { Row(url: $0, speaker: ConversationTrack(url: $0).speaker) }
    }
}

/// The model and language a queued conversation runs with.
struct ConversationRun: Equatable {
    let model: String
    let language: String?
}

extension AppModel {

    /// File ▸ New Multi-Track Transcript…, or the Queue's offer with the files it holds.
    func presentConversationSheet(files: [URL] = [], replacesQueuedFiles: Bool = false) {
        guard features.isEnabled(.batch) else { return }
        conversationDraft = ConversationDraft(files: files, replacesQueuedFiles: replacesQueuedFiles)
    }

    func closeConversationSheet() {
        conversationDraft = nil
    }

    /// The files of an intake that queued two or more, while enough of them are still in the queue to combine.
    var offeredConversationFiles: [URL]? {
        guard let offer = conversationOffer else { return nil }
        let queued = Set(batchJobs.lazy.filter { $0.tracks == nil }.map(\.url))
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
            conversationDraft?.add(media)
        }
    }

    /// One queued job for the whole conversation, run with the model and language the sheet showed.
    @discardableResult
    func startConversation() -> BatchJob? {
        guard let draft = conversationDraft, draft.problem == nil else { return nil }
        let tracks = draft.tracks
        let title = ConversationTracks.title(for: tracks.map(\.url))
        let job = BatchJob(
            url: Self.conversationMixdownURL(title: title),
            folderID: windowIntakeFolder ?? queueDefaultFolder,
            tracks: tracks
        )
        batchConversations[job.id] = ConversationRun(model: selectedModel, language: selectedLanguage)
        conversationDraft = nil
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
    nonisolated static func conversationMixdownURL(title: String) -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-conversation-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent((name.isEmpty || name.hasPrefix(".") ? "Conversation" : name) + ".m4a")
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
        }
    }
}
