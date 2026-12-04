import Foundation
import ParolaCore

enum InflightRecovery {
    struct Outcome: Equatable {
        var recovered = 0
        var deleted = 0
    }

    struct Checkpoint: Codable, Equatable {
        var segments: [TranscriptSegment]
        var language: String?
        var modelName: String
        var takeMarkers: [TimeInterval]?
        var startedAt: Date?
    }

    static func checkpointURL(for take: URL) -> URL {
        take.appendingPathExtension("json")
    }

    /// The folder takes are written to: kept out of backups, and writable while the phone is locked.
    static func prepareFolder(_ folder: URL) {
        let fileManager = FileManager.default
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        try? fileManager.setAttributes(protection, ofItemAtPath: folder.path)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var url = folder
        try? url.setResourceValues(excluded)
    }

    static func writeCheckpoint(_ checkpoint: Checkpoint, for take: URL) {
        var stamped = checkpoint
        stamped.startedAt = checkpoint.startedAt ?? creationDate(of: take)
        guard let data = try? JSONEncoder().encode(stamped) else { return }
        try? data.write(to: checkpointURL(for: take), options: .atomic)
    }

    static func discard(_ take: URL) {
        try? FileManager.default.removeItem(at: take)
        try? FileManager.default.removeItem(at: checkpointURL(for: take))
    }

    static func isRecoveredTitle(_ title: String) -> Bool {
        title.hasSuffix(String(localized: "(recovered)"))
    }

    static func takeName(startedAt: Date) -> String {
        String(localized: "Recording — \(AppFormat.dateAndTime(startedAt))")
    }

    static func takeName(for take: URL) -> String {
        takeName(startedAt: creationDate(of: take) ?? Date())
    }

    static func recoveredTitle(startedAt: Date) -> String {
        "\(takeName(startedAt: startedAt)) \(String(localized: "(recovered)"))"
    }

    private static func creationDate(of file: URL) -> Date? {
        try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    /// Takes a pre-recovery build left in the temp folder, moved to `folder` for the normal sweep.
    @discardableResult
    static func rescueLegacyTakes(from temporary: URL, into folder: URL, launchedAt: Date = Date()) -> Int {
        let fileManager = FileManager.default
        var moved = 0
        for file in (try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [] where RecordingScratch.isTake(file) {
            if let created = creationDate(of: file), created >= launchedAt { continue }
            let target = folder.appendingPathComponent(file.lastPathComponent)
            guard !fileManager.fileExists(atPath: target.path) else { continue }
            if (try? fileManager.moveItem(at: file, to: target)) != nil { moved += 1 }
        }
        return moved
    }

    /// Brings back the takes a kill left in `folder`; a take that already reached the library goes without a second entry.
    @concurrent
    static func sweep(
        folder: URL, library: LibraryStore,
        isInUse: @Sendable (URL) async -> Bool,
        finish: @Sendable (Transcript) async -> Transcript = { $0 }
    ) async -> Outcome {
        let launchedAt = Date()
        var outcome = Outcome()
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !isCheckpoint(file) {
            if await isInUse(file) { continue }
            if let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, created >= launchedAt { continue }
            guard RecordingScratch.isTake(file) else {
                if (try? fileManager.removeItem(at: file)) != nil { outcome.deleted += 1 }
                continue
            }
            let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard bytes > RecordingScratch.emptyTakeBytes else {
                discard(file)
                outcome.deleted += 1
                continue
            }
            WAVHeaderRepair.makeReadable(file)
            let digest = await SourceDigest.digest(of: file)
            if let digest, await library.hasEntry(digest: digest) {
                discard(file)
                outcome.deleted += 1
                continue
            }
            let saved = await bringBack(file, digest: digest, into: library, finish: finish)
            if saved { outcome.recovered += 1 }
        }
        removeOrphanCheckpoints(in: folder)
        return outcome
    }

    private static func bringBack(
        _ take: URL, digest: String?, into library: LibraryStore, finish: @Sendable (Transcript) async -> Transcript
    ) async -> Bool {
        let checkpoint = (try? Data(contentsOf: checkpointURL(for: take)))
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) }
        let startedAt = checkpoint?.startedAt ?? creationDate(of: take) ?? Date()
        let transcript = Transcript(
            segments: checkpoint?.segments ?? [],
            language: checkpoint?.language ?? "auto",
            modelName: checkpoint?.modelName ?? "",
            sourceURL: take
        )
        let finished = await finish(transcript)
        do {
            _ = try await library.add(
                transcript: finished,
                audioSource: take,
                title: recoveredTitle(startedAt: startedAt),
                sourceDigest: digest,
                source: .microphone,
                takeMarkers: checkpoint?.takeMarkers
            )
        } catch {
            ParolaLog.error(.appRecovery, "an orphaned take could not be brought back", [.error: .error(error)])
            return false
        }
        discard(take)
        return true
    }

    private static func isCheckpoint(_ file: URL) -> Bool {
        file.lastPathComponent.hasSuffix(".wav.json")
    }

    private static func removeOrphanCheckpoints(in folder: URL) {
        let fileManager = FileManager.default
        for file in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where isCheckpoint(file) {
            let take = file.deletingPathExtension()
            if !fileManager.fileExists(atPath: take.path) { try? fileManager.removeItem(at: file) }
        }
    }
}
