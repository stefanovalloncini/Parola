import Foundation

/// The speaker models beside the transcription models: SpeakerKit's for a file's speakers and FluidAudio's for a live take's.
extension ModelStore {
    /// SpeakerKit's Hub download base is the models folder, so its repo lands where every other model does.
    public static let speakerKitRepo = "argmaxinc/speakerkit-coreml"

    /// What a transcript records as its speaker model once SpeakerKit labels it: the version of the segmenter and embedder it runs.
    public static let speakerKitModelName = "pyannote-v3"

    /// What a failure calls the speaker models, which have no name in the catalog.
    static let speakerDetectionName = "Speaker detection"

    /// What SpeakerKit's segmenter, embedder and clusterer take on disk.
    static let speakerKitBytes: Int64 = 12_000_000

    public var speakerKitDirectory: URL {
        directory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(Self.speakerKitRepo, isDirectory: true)
    }

    var speakerModelDirectories: [URL] {
        [speakerKitDirectory, IncrementalSpeakerLabeler.modelsDirectory(store: self)]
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

    var speakerKitIsOnDisk: Bool {
        ["speaker_segmenter", "speaker_embedder", "speaker_clusterer"].allSatisfy { name in
            let folder = speakerKitDirectory.appendingPathComponent(name, isDirectory: true)
            return !((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty
        }
    }

    /// The policy and room checks every model download passes, before SpeakerKit fetches its models.
    func checkSpeakerKitDownload() throws {
        guard !speakerKitIsOnDisk else { return }
        try checkDownloadsAllowed()
        let held = Int64(sizeOnDisk(at: speakerKitDirectory) ?? 0)
        try checkRoom(
            needing: max(0, Self.speakerKitBytes - held) + Self.spareDiskBytes,
            for: Self.speakerDetectionName,
            logging: [:]
        )
    }

    /// What the live labeler's segmenter and voice model take on disk: 14 MB measured, with headroom.
    static let speakerLabelerBytes: Int64 = 30_000_000

    /// The policy and room checks every model download passes, before the live labeler's models are fetched.
    func checkSpeakerLabelerDownload() throws {
        guard !IncrementalSpeakerLabeler.modelsInstalled(store: self) else { return }
        try checkDownloadsAllowed()
        let held = Int64(sizeOnDisk(at: IncrementalSpeakerLabeler.modelsDirectory(store: self)) ?? 0)
        try checkRoom(
            needing: max(0, Self.speakerLabelerBytes - held) + Self.spareDiskBytes,
            for: Self.speakerDetectionName,
            logging: [:]
        )
    }
}
