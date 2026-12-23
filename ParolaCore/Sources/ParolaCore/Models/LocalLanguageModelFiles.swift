import Foundation

/// The language models beside the speech models: one pinned file each, in its repository's folder.
extension ModelStore {
    public func languageModelDirectory(for model: LocalLanguageModel) -> URL {
        directory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(model.repo, isDirectory: true)
    }

    public func languageModelFile(for model: LocalLanguageModel) -> URL {
        languageModelDirectory(for: model).appendingPathComponent(model.file, isDirectory: false)
    }

    /// Only a download that finished at the pinned revision counts; a half-written file never does.
    public func isInstalled(_ model: LocalLanguageModel) -> Bool {
        HuggingFaceDownloader.installedRevision(at: languageModelDirectory(for: model)) == model.revision
            && FileManager.default.fileExists(atPath: languageModelFile(for: model).path)
            && HuggingFaceDownloader.holdsEveryFile(at: languageModelDirectory(for: model))
    }

    /// Downloads the model through the same policy, room and keep-awake checks as a speech model, going on from what an earlier try left.
    public func download(
        _ model: LocalLanguageModel,
        urlSession: URLSession = .shared,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if isInstalled(model) {
            progress?(1.0)
            return
        }
        try checkDownloadsAllowed()
        let destination = languageModelDirectory(for: model)
        try checkFolderIsHere(for: model.displayName)
        try checkRoom(
            needing: max(0, model.sizeBytes - Int64(sizeOnDisk(at: destination) ?? 0)) + Self.spareDiskBytes,
            for: model.displayName,
            logging: [.bytes: .bytes(model.sizeBytes)]
        )
        let awake = KeepAwake.system.hold("Downloading a model")
        defer { awake.end() }
        try await downloadGate.serialized(model.id) {
            ParolaLog.info(.models, "language model download starting", [.bytes: .bytes(model.sizeBytes)])
            do {
                try await HuggingFaceDownloader.snapshot(
                    repo: model.repo,
                    revision: model.revision,
                    include: [model.file],
                    to: destination,
                    urlSession: urlSession,
                    progress: progress
                )
            } catch {
                if isCancellation(error) { throw CancellationError() }
                ParolaLog.error(.models, "language model download failed", [.error: .error(error)])
                throw error
            }
        }
    }

    /// What an earlier download left of a model that isn't whole; nil when there is nothing to go on from.
    public func incomplete(_ model: LocalLanguageModel) -> IncompleteModel? {
        guard !isInstalled(model) else { return nil }
        return incomplete(at: languageModelDirectory(for: model), id: model.id)
    }

    /// Gives back the space of a download the person gave up on, once it has let go of the folder.
    public func discardUnfinishedDownload(_ model: LocalLanguageModel) async throws {
        try await downloadGate.serialized(model.id) {
            try HuggingFaceDownloader.discardUnfinished(at: self.languageModelDirectory(for: model))
        }
    }

    public func delete(_ model: LocalLanguageModel) throws {
        try remove([languageModelDirectory(for: model)], describedBy: model.displayName)
    }
}
