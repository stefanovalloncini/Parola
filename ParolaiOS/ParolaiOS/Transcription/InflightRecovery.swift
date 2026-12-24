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
        var takeNotes: [TakeNote]?
        var startedAt: Date?

        /// No model name until there are words, so a take with only marks or notes still offers Transcribe.
        var modelRun: String { segments.isEmpty ? "" : modelName }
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
        // The times of single words are most of a long take's text, and all of it is written again each time.
        stamped.segments = checkpoint.segments.map { line in
            var line = line
            line.words = nil
            return line
        }
        guard let data = try? JSONEncoder().encode(stamped) else { return }
        try? data.write(to: checkpointURL(for: take), options: .atomic)
    }

    /// The checkpoint goes first: left alone, it would bring its notes back a second time.
    static func discard(_ take: URL) {
        discardCheckpoint(of: take)
        try? FileManager.default.removeItem(at: take)
    }

    static func discardCheckpoint(of take: URL) {
        try? FileManager.default.removeItem(at: checkpointURL(for: take))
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

    static func creationDate(of file: URL) -> Date? {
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
                switch await bringBackNotes(of: file, into: library) {
                case .saved: outcome.recovered += 1
                case .failed: continue
                case .none: outcome.deleted += 1
                }
                discard(file)
                continue
            }
            WAVHeaderRepair.makeReadable(file)
            let digest = await SourceDigest.digest(of: file)
            if let digest, await library.hasEntry(digest: digest) {
                await addMissingNotes(of: file, digest: digest, to: library)
                discard(file)
                outcome.deleted += 1
                continue
            }
            let saved = await bringBack(file, digest: digest, into: library, finish: finish)
            if saved { outcome.recovered += 1 }
        }
        for file in files where isCheckpoint(file) {
            let take = file.deletingPathExtension()
            guard !fileManager.fileExists(atPath: take.path), fileManager.fileExists(atPath: file.path) else { continue }
            if await isInUse(take) { continue }
            switch await bringBackNotes(of: take, into: library) {
            case .saved: outcome.recovered += 1
            case .failed: continue
            case .none: break
            }
            discardCheckpoint(of: take)
        }
        return outcome
    }

    private static func readCheckpoint(of take: URL) -> Checkpoint? {
        (try? Data(contentsOf: checkpointURL(for: take))).flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) }
    }

    private enum LoneNotes {
        case none, saved, failed
    }

    /// What was written about a take that left no audio, in an entry of its own.
    private static func bringBackNotes(of take: URL, into library: LibraryStore) async -> LoneNotes {
        guard let checkpoint = readCheckpoint(of: take), let notes = checkpoint.takeNotes, !notes.isEmpty else { return .none }
        do {
            _ = try await library.add(
                transcript: Transcript(
                    segments: checkpoint.segments, language: checkpoint.language ?? "auto", modelName: checkpoint.modelRun
                ),
                audioSource: nil,
                title: recoveredTitle(startedAt: checkpoint.startedAt ?? creationDate(of: take) ?? Date()),
                source: .microphone,
                takeMarkers: checkpoint.takeMarkers,
                takeNotes: notes
            )
            return .saved
        } catch {
            ParolaLog.error(.appRecovery, "an orphaned take's notes could not be brought back", [.error: .error(error)])
            return .failed
        }
    }

    /// The crash came after the save and before the lines typed during it followed; the lines the entry has may be newer than these.
    private static func addMissingNotes(of take: URL, digest: String, to library: LibraryStore) async {
        guard let notes = readCheckpoint(of: take)?.takeNotes, let entry = await library.findEntry(digest: digest) else { return }
        let kept = Set(entry.takeNotes.map(\.id))
        let missing = notes.filter { !kept.contains($0.id) }
        guard !missing.isEmpty else { return }
        _ = try? await library.mergeTakeNotes(missing, for: entry.id)
    }

    private static func bringBack(
        _ take: URL, digest: String?, into library: LibraryStore, finish: @Sendable (Transcript) async -> Transcript
    ) async -> Bool {
        let checkpoint = readCheckpoint(of: take)
        let startedAt = checkpoint?.startedAt ?? creationDate(of: take) ?? Date()
        let transcript = Transcript(
            segments: checkpoint?.segments ?? [],
            language: checkpoint?.language ?? "auto",
            modelName: checkpoint?.modelRun ?? "",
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
                takeMarkers: checkpoint?.takeMarkers,
                takeNotes: checkpoint?.takeNotes ?? [],
                // The lines were saved every few seconds, so the last words before the end are missing.
                isLiveText: !finished.segments.isEmpty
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
}
