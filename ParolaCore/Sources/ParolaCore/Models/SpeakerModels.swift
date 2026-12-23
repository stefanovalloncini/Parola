import FluidAudio
import Foundation

/// A set of models that tells speakers apart. Neither has a row in the catalog; whatever needs one first fetches it.
public enum SpeakerModel: String, CaseIterable, Sendable {
    /// SpeakerKit's, for the speakers of a finished file.
    case file = "speaker-detection"
    /// FluidAudio's, for the speakers of live text and the voices Parola knows.
    case live = "live-speaker-detection"

    public var id: String { rawValue }

    /// What a failure calls the models; the apps put it in their own language.
    public var name: String {
        switch self {
        case .file: ModelStore.speakerDetectionName
        case .live: "Live speaker detection"
        }
    }

    public var sizeBytes: Int64 {
        switch self {
        case .file: 11_243_231
        case .live: 13_720_676
        }
    }

    var repo: String {
        switch self {
        case .file: ModelStore.speakerKitRepo
        case .live: Repo.diarizer.remotePath
        }
    }

    var revision: String {
        switch self {
        case .file: "556fc52a13327837688f02289457cded017802e9"
        case .live: Repo.diarizer.revision
        }
    }

    /// The folders SpeakerKit and FluidAudio look in on this system.
    var include: [String] {
        switch self {
        case .file: ["speaker_segmenter/pyannote-v3/W8A16/", "speaker_embedder/pyannote-v3/W8A16/", "speaker_clusterer/pyannote-v4/W32A32/"]
        case .live: ModelNames.Diarizer.requiredModels.sorted().map { $0 + "/" }
        }
    }

    /// Without these nothing loads, whoever downloaded the rest.
    fileprivate var essentials: [String] {
        switch self {
        case .file:
            [
                "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin",
                "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin",
                "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin",
                "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin",
            ]
        case .live: ModelNames.Diarizer.requiredModels.sorted()
        }
    }
}

extension ModelStore {
    /// SpeakerKit's Hub download base is the models folder, so its repo lands where every other model does.
    public static let speakerKitRepo = "argmaxinc/speakerkit-coreml"

    /// What a transcript records as its speaker model once SpeakerKit labels it: the version of the segmenter and embedder it runs.
    public static let speakerKitModelName = "pyannote-v3"

    /// What a failure calls the speaker models, which have no name in the catalog.
    static let speakerDetectionName = "Speaker detection"

    func directory(of model: SpeakerModel) -> URL {
        switch model {
        case .file:
            directory
                .appendingPathComponent("models", isDirectory: true)
                .appendingPathComponent(Self.speakerKitRepo, isDirectory: true)
        case .live: IncrementalSpeakerLabeler.modelsDirectory(store: self)
        }
    }

    var speakerModelDirectories: [URL] {
        SpeakerModel.allCases.map(directory(of:))
    }

    /// Nil when neither model is on disk. Walks both trees, so callers keep it off the main thread.
    public func speakerModelsSize() -> Int64? {
        let sizes = speakerModelDirectories.compactMap { sizeOnDisk(at: $0) }
        return sizes.isEmpty ? nil : Int64(sizes.reduce(0, +))
    }

    /// Both come back on their own the next time speakers are detected.
    public func deleteSpeakerModels() throws {
        try remove(speakerModelDirectories, describedBy: "speaker models")
    }

    /// A download still running or cut short, and one that lost a file since, read as not installed.
    public func isInstalled(_ model: SpeakerModel) -> Bool {
        let folder = directory(of: model)
        return !HuggingFaceDownloader.isUnfinished(at: folder) && HuggingFaceDownloader.holdsEveryFile(at: folder)
            && model.essentials.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// What an earlier download left of a model that isn't whole; nil when there is nothing to go on from.
    public func incomplete(_ model: SpeakerModel) -> IncompleteModel? {
        guard !isInstalled(model) else { return nil }
        return incomplete(at: directory(of: model), id: model.id)
    }

    /// Downloads the models through the same policy, room and keep-awake checks as a speech model, going on from what an earlier try left.
    /// A second request waits for the first rather than writing beside it.
    public func download(
        _ model: SpeakerModel, urlSession: URLSession = .shared, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard !isInstalled(model) else {
            progress?(1)
            return
        }
        try checkDownload(of: model)
        try checkFolderIsHere(for: model.name)
        let awake = KeepAwake.system.hold("Downloading a model")
        defer { awake.end() }
        try await downloadGate.serialized(model.id) {
            guard !isInstalled(model) else { return }
            let folder = directory(of: model)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let held = Self.hold(folder)
            defer { close(held) }
            do {
                try await HuggingFaceDownloader.snapshot(
                    repo: model.repo, revision: model.revision, include: model.include, to: folder, urlSession: urlSession, progress: progress
                )
            } catch {
                if isCancellation(error) { throw CancellationError() }
                ParolaLog.error(.models, "speaker models download failed", [.error: .error(error)])
                throw ModelDownloadFailure.wrapping(error, model: model.name)
            }
        }
        progress?(1)
    }

    /// Gives back what a download given up on had fetched. Models that were here before stay.
    public func discardUnfinishedDownload(_ model: SpeakerModel) async throws {
        try await downloadGate.serialized(model.id) {
            try HuggingFaceDownloader.discardUnfinished(at: directory(of: model))
        }
    }

    /// They come back on their own the next time speakers are detected.
    public func delete(_ model: SpeakerModel) async throws {
        try await downloadGate.serialized(model.id) {
            let folder = directory(of: model)
            guard !Self.isHeldByAnotherProgram(folder) else {
                throw ParolaError.modelDownloadFailed(model.name, underlying: FixedFailureText.modelFetchedElsewhere)
            }
            try remove([folder], describedBy: "speaker models")
        }
    }

    /// Holds models that failed to load against the checksums their download left, so the next download mends the files that differ.
    func recheck(_ model: SpeakerModel) throws {
        guard isInstalled(model) else { return }
        _ = try HuggingFaceDownloader.check(directory(of: model), repo: model.repo, revision: model.revision)
    }

    /// The policy and room checks every model download passes.
    func checkDownload(of model: SpeakerModel) throws {
        guard !isInstalled(model) else { return }
        try checkDownloadsAllowed()
        let held = Int64(sizeOnDisk(at: directory(of: model)) ?? 0)
        try checkRoom(needing: max(0, model.sizeBytes - held) + Self.spareDiskBytes, for: model.name, logging: [:])
    }
}
