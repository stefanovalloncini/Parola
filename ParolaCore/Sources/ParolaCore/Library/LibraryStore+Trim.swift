import AVFoundation
import Darwin
import Foundation

/// A step of a trim or a restore, named for the test seam that runs after it.
enum TrimStep: Equatable, Sendable {
    case rendering(Double)
    case originalStaged
    case originalListed
    case newStaged
    case swapped
}

/// Thrown by a test seam to stop a trim as a crash would: what is on disk stays as it is.
struct TrimCrash: Error {}

/// The content an edit was made from, so a save never lands on content a trim or a restore swapped in since.
public struct ContentStamp: Sendable, Equatable {
    public let id: UUID?

    public init(_ id: UUID?) {
        self.id = id
    }
}

extension LibraryStore {
    public struct TrimOutcome: Sendable {
        /// The entry as it is now, trimmed.
        public let entry: LibraryEntry
        /// The copy in Recently Deleted that holds the entry as it was.
        public let original: LibraryEntry
        public let plan: TrimPlan
        public let transcript: Transcript
        public let droppedSegments: Set<Int>
        public let droppedFlags: Int
    }

    public struct RestoreOutcome: Sendable {
        public let entry: LibraryEntry
        /// The content the restore moved aside, now its own copy in Recently Deleted.
        public let replaced: LibraryEntry
    }

    /// The library's folder for a trim's scratch, named so no scan or launch salvage takes what is in it for an entry.
    public nonisolated static let trimFolderName = ".trim"

    private nonisolated func bundle(_ id: LibraryEntry.ID) -> URL {
        libraryURL.appendingPathComponent("\(id).parola", isDirectory: true)
    }

    /// Cuts `ranges` out of the entry's recording, in seconds of the recording as it is. A range that reaches the
    /// entry's end runs to the end of the file. The entry as it was becomes its own copy in Recently Deleted before the
    /// entry changes, and the audio and everything timed by it change together in one rename. A recording with a picture
    /// is cut where frames start and its picture is encoded again, which takes minutes for an hour; `keepAwake` holds off
    /// idle sleep while it renders. `stop` ends it until the swap starts; so does cancelling the task.
    public func trim(
        _ id: LibraryEntry.ID,
        removing ranges: [Range<Double>],
        at now: Date = Date(),
        stop: AudioTrim.Stop = AudioTrim.Stop(),
        hasRoom: @Sendable (Int64) async -> Bool = { _ in true },
        keepAwake: KeepAwake = .system,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> TrimOutcome {
        try await withTaskCancellationHandler {
            try await runTrim(id, removing: ranges, at: now, stop: stop, hasRoom: hasRoom, keepAwake: keepAwake, progress: progress)
        } onCancel: {
            stop.stop()
        }
    }

    private func runTrim(
        _ id: LibraryEntry.ID,
        removing ranges: [Range<Double>],
        at now: Date,
        stop: AudioTrim.Stop,
        hasRoom: @Sendable (Int64) async -> Bool,
        keepAwake: KeepAwake,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TrimOutcome {
        let live = bundle(id)
        let read = try await readForTrim(id, stop: stop, progress: progress)
        let source = read.source
        let length = read.manifest.durationSeconds ?? read.transcript.durationSeconds ?? source.seconds
        let reaching = source.video?.frames.onTicks(ranges, length: length)
            ?? ranges.map { $0.upperBound >= length ? $0.lowerBound..<Double.infinity : $0 }
        guard let plan = TrimPlan(removing: reaching, duration: source.seconds, sampleRate: source.sampleRate) else {
            throw TrimRefusal.nothingToRemove
        }
        let reading = read.reading
        var needed = source.bytes(keeping: plan.keptDuration)
        if !read.clones { needed += 2 * Self.bytes(of: live) }
        guard await hasRoom(needed) else { throw TrimRefusal.notEnoughRoom }

        let scratch = libraryURL
            .appendingPathComponent(Self.trimFolderName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        var listed: URL?
        var swapped = false
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let rendered = try await render(source, plan: plan, into: scratch, stop: stop, keepAwake: keepAwake) { fraction in
                progress(reading + (1 - reading) * fraction)
            }
            await trimRendered?()
            let checked = source.video == nil
                ? try AudioTrim.measured(rendered.url, source: source, plan: plan)
                : try await VideoTrim.measured(rendered.url, source: source, plan: plan)
            if stop.isStopped { throw CancellationError() }
            await beginMutation(of: id)
            defer { endMutation(of: id) }
            let stampBefore = Self.folderStamp(of: libraryURL)
            let committed = try commitTrim(
                id, source: source, rendered: checked, plan: plan, scratch: scratch, at: now,
                listed: &listed, swapped: &swapped
            )
            cachedLoaded.remove(id)
            adoptFolderStamp(ifUnchangedFrom: stampBefore)
            let entry = (try? recacheEntry(at: live)) ?? committed.entry
            let original = (try? recacheEntry(at: committed.original)) ?? committed.originalEntry
            await indexEntry(entry, transcript: committed.transcript)
            return TrimOutcome(
                entry: entry, original: original, plan: plan, transcript: committed.transcript,
                droppedSegments: committed.dropped, droppedFlags: committed.droppedFlags
            )
        } catch let crash as TrimCrash {
            throw crash
        } catch {
            if !swapped { discard(listed: listed, scratch: scratch) }
            throw error
        }
    }

    /// Runs the checks a trim makes before it renders, all of them on the files, and throws the first refusal: the sheet
    /// asks when it opens, so a recording no cut can trim says so before any cut is drawn.
    public func checkTrim(_ id: LibraryEntry.ID) async throws {
        let stop = AudioTrim.Stop()
        _ = try await withTaskCancellationHandler {
            try await readForTrim(id, stop: stop) { _ in }
        } onCancel: {
            stop.stop()
        }
    }

    private struct TrimReading {
        let manifest: ParolaDocument.Manifest
        let transcript: Transcript
        let source: AudioTrim.Source
        let clones: Bool
        /// The share of the progress the reading takes: a picture's render takes far longer than reading its sound.
        let reading: Double
    }

    private func readForTrim(
        _ id: LibraryEntry.ID, stop: AudioTrim.Stop, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> TrimReading {
        let live = bundle(id)
        guard FileManager.default.fileExists(atPath: live.path) else { throw LibraryError.notFound(id) }
        let manifest = try makeEntry(bundleURL: live).manifest
        guard manifest.deletedAt == nil else { throw TrimRefusal.inRecentlyDeleted }
        guard let media = ParolaDocument.audioURL(in: live, manifest: manifest) else { throw TrimRefusal.noAudio }
        let volume = Self.volumeSupport(at: libraryURL)
        guard volume.swap else { throw TrimRefusal.volumeCannotSwap }
        let transcript = try await storedTranscript(id: id, at: live)
        let picture = await Self.hasPicture(media)
        let cloning = volume.clone && !copiesBundles
        if picture, !cloning { throw TrimRefusal.volumeCannotClone }
        let reading = picture ? 0.02 : 0.3
        let source = try await AudioTrim.check(
            media: media, transcript: transcript, duration: manifest.durationSeconds, stop: stop
        ) { progress(reading * $0) }
        if source.video != nil, !cloning { throw TrimRefusal.volumeCannotClone }
        return TrimReading(manifest: manifest, transcript: transcript, source: source, clones: volume.clone, reading: reading)
    }

    /// The render holds off idle sleep from its first frame until it ends, however it ends.
    private func render(
        _ source: AudioTrim.Source, plan: TrimPlan, into scratch: URL, stop: AudioTrim.Stop, keepAwake: KeepAwake,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AudioTrim.Rendered {
        let hold = keepAwake.hold("Trimming a recording")
        defer { hold.end() }
        let report: @Sendable (Double) throws -> Void = { [trimStep] fraction in
            try trimStep?(.rendering(fraction))
            progress(fraction)
        }
        if source.video != nil {
            return try await VideoTrim.render(source, plan: plan, into: scratch, stop: stop, progress: report)
        }
        return try await offActorThrowingIO(qos: .utility) {
            try AudioTrim.render(source, plan: plan, into: scratch, stop: stop, progress: report)
        }
    }

    /// A first look, for the early refusal and the progress split; the check itself fails closed on a track it can't load.
    private nonisolated static func hasPicture(_ media: URL) async -> Bool {
        (try? await AVURLAsset(url: media).loadTracks(withMediaType: .video).isEmpty == false) ?? false
    }

    /// Whether a bundle's media has a picture, so a restore never copies gigabytes inside the entry's turn.
    private nonisolated static func holdsPicture(_ bundle: URL) async -> Bool {
        guard let manifest = Self.manifest(at: bundle), let media = ParolaDocument.audioURL(in: bundle, manifest: manifest) else { return false }
        return await hasPicture(media)
    }

    private struct CommittedTrim {
        let original: URL
        let transcript: Transcript
        let dropped: Set<Int>
        let droppedFlags: Int
        /// What the two entries are once the swap is done, for when one can't be read back.
        let entry: LibraryEntry
        let originalEntry: LibraryEntry
    }

    /// Reads the entry, lists its copy, stages the trimmed bundle and swaps it in without suspending, so no other call lands between.
    private func commitTrim(
        _ id: LibraryEntry.ID,
        source: AudioTrim.Source,
        rendered: AudioTrim.Rendered,
        plan: TrimPlan,
        scratch: URL,
        at now: Date,
        listed: inout URL?,
        swapped: inout Bool
    ) throws -> CommittedTrim {
        let fm = FileManager.default
        let live = bundle(id)
        guard fm.fileExists(atPath: live.path) else { throw LibraryError.notFound(id) }
        let manifest = try makeEntry(bundleURL: live).manifest
        guard manifest.deletedAt == nil else { throw TrimRefusal.inRecentlyDeleted }
        guard let media = ParolaDocument.audioURL(in: live, manifest: manifest),
              media.lastPathComponent == source.url.lastPathComponent,
              AudioTrim.AudioStamp(of: media) == source.stamp
        else { throw TrimRefusal.audioChanged }
        let result = TranscriptTrim.apply(plan, to: try Self.readStoredTranscript(at: live))
        let previous = try PreviousTranscriptFile.read(in: live).map { TranscriptTrim.apply(plan, to: $0).transcript }
        let contentID = UUID()
        let name = uniqueEntryName(at: now)

        let staged = scratch.appendingPathComponent("original.parola", isDirectory: true)
        try stage(live, to: staged, holdingPicture: source.video != nil)
        try ParolaDocument.updateManifest(at: staged) { manifest in
            manifest.deletedAt = now
            manifest.replacedBy = ReplacedContent(entryID: id, contentID: contentID, kind: .beforeTrim, committed: false)
        }
        try flush(staged.appendingPathComponent("manifest.json"))
        try trimStep?(.originalStaged)

        let original = libraryURL.appendingPathComponent("\(name).parola", isDirectory: true)
        try fm.moveItem(at: staged, to: original)
        listed = original
        bundleNames?.insert(original.lastPathComponent)
        try trimStep?(.originalListed)

        let next = scratch.appendingPathComponent("new.parola", isDirectory: true)
        try stage(live, to: next, leavingMedia: true, holdingPicture: source.video != nil)
        Self.removeMedia(in: next)
        let audioName = "audio.\(rendered.url.pathExtension)"
        let audio = next.appendingPathComponent(audioName)
        try fm.moveItem(at: rendered.url, to: audio)
        var transcript = result.transcript
        transcript.durationSeconds = rendered.seconds
        let transcriptURL = next.appendingPathComponent("transcript.json")
        try Self.encodedTranscript(transcript).write(to: transcriptURL, options: .atomic)
        var written = [audio, transcriptURL]
        if let previous {
            try PreviousTranscriptFile.write(previous, in: next)
            written.append(PreviousTranscriptFile.url(in: next))
        }
        var stamped = TranscriptTrim.manifest(manifest, plan: plan, result: result)
        stamped.audioFilename = audioName
        stamped.durationSeconds = rendered.seconds
        stamped.contentID = contentID
        stamped.trimmed = TrimStamp(at: now, removedSeconds: plan.removedSeconds, originalEntryID: name)
        stamped.updatedAt = now
        stamped.replacedBy = nil
        try ParolaDocument.updateManifest(at: next) { $0 = stamped }
        written.append(next.appendingPathComponent("manifest.json"))
        for file in written { try flush(file) }
        try trimStep?(.newStaged)

        try Self.swap(next, live)
        swapped = true
        try afterSwap()

        if (try? ParolaDocument.updateManifest(at: original) { $0.replacedBy?.committed = true }) != nil {
            try? fm.removeItem(at: scratch)
        }
        var listedManifest = manifest
        listedManifest.deletedAt = now
        listedManifest.replacedBy = ReplacedContent(entryID: id, contentID: contentID, kind: .beforeTrim, committed: true)
        return CommittedTrim(
            original: original, transcript: transcript, dropped: result.dropped,
            droppedFlags: (manifest.flags ?? []).count - (stamped.flags ?? []).count,
            entry: LibraryEntry(id: id, bundleURL: live, manifest: stamped),
            originalEntry: LibraryEntry(id: name, bundleURL: original, manifest: listedManifest)
        )
    }

    /// Only a simulated crash stops anything once the swap is done: the entry is already the new one.
    private func afterSwap() throws {
        do {
            try trimStep?(.swapped)
        } catch let crash as TrimCrash {
            throw crash
        } catch {}
    }

    /// The scratch goes only once the listed copy has, so a copy that won't go is settled at the next launch.
    private func discard(listed: URL?, scratch: URL) {
        if let listed {
            let gone = (try? FileManager.default.removeItem(at: listed)) != nil
            bundleNames?.remove(listed.lastPathComponent)
            invalidateListCaches()
            guard gone else { return }
        }
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Swaps the entry's content with that of its Recently Deleted copy `copyID`, which a trim or an earlier restore
    /// made: Undo and Redo of a trim, and Restore Original. The entry keeps its title, folder, labels, pin, category,
    /// dates and deliveries; everything else comes from the copy. What it held goes to Recently Deleted as a copy of the
    /// other kind, and the copy restored from goes.
    public func restoreReplacedContent(
        of id: LibraryEntry.ID, from copyID: LibraryEntry.ID, at now: Date = Date()
    ) async throws -> RestoreOutcome {
        let live = bundle(id)
        let copy = bundle(copyID)
        guard FileManager.default.fileExists(atPath: live.path) else { throw LibraryError.notFound(id) }
        guard copyID != id else { throw TrimRefusal.originalGone }
        guard Self.volumeSupport(at: libraryURL).swap else { throw TrimRefusal.volumeCannotSwap }
        var picture = await Self.holdsPicture(live)
        if !picture { picture = await Self.holdsPicture(copy) }
        let turns = [id, copyID].sorted()
        for turn in turns { await beginMutation(of: turn) }
        defer { for turn in turns { endMutation(of: turn) } }
        let scratch = libraryURL
            .appendingPathComponent(Self.trimFolderName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let stampBefore = Self.folderStamp(of: libraryURL)
        var listed: URL?
        var swapped = false
        let replaced: RestoreOutcome
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            replaced = try commitRestore(
                id, copyID: copyID, scratch: scratch, picture: picture, at: now, listed: &listed, swapped: &swapped
            )
        } catch let crash as TrimCrash {
            throw crash
        } catch {
            if !swapped { discard(listed: listed, scratch: scratch) }
            throw error
        }
        try? FileManager.default.removeItem(at: copy)
        bundleNames?.remove(copy.lastPathComponent)
        removeFromCaches(id: copyID)
        cachedLoaded.remove(id)
        adoptFolderStamp(ifUnchangedFrom: stampBefore)
        let entry = (try? recacheEntry(at: live)) ?? replaced.entry
        let moved = (try? recacheEntry(at: replaced.replaced.bundleURL)) ?? replaced.replaced
        await deindexEntry(id: copyID)
        if let transcript = await transcriptForReindex(id, at: live) {
            await indexEntry(entry, transcript: transcript)
        }
        return RestoreOutcome(entry: entry, replaced: moved)
    }

    /// The outcome it hands back is what the two entries are once the swap is done, for when one can't be read back.
    private func commitRestore(
        _ id: LibraryEntry.ID, copyID: LibraryEntry.ID, scratch: URL, picture: Bool, at now: Date, listed: inout URL?, swapped: inout Bool
    ) throws -> RestoreOutcome {
        let fm = FileManager.default
        let live = bundle(id)
        let copy = bundle(copyID)
        guard fm.fileExists(atPath: live.path) else { throw LibraryError.notFound(id) }
        let manifest = try makeEntry(bundleURL: live).manifest
        guard manifest.deletedAt == nil else { throw TrimRefusal.inRecentlyDeleted }
        guard fm.fileExists(atPath: copy.path),
              let copyManifest = try? makeEntry(bundleURL: copy).manifest,
              copyManifest.deletedAt != nil,
              let link = copyManifest.replacedBy, link.entryID == id, link.committed
        else { throw TrimRefusal.originalGone }
        let contentID = UUID()
        let name = uniqueEntryName(at: now)

        let staged = scratch.appendingPathComponent("original.parola", isDirectory: true)
        try stage(live, to: staged, holdingPicture: picture)
        try ParolaDocument.updateManifest(at: staged) { manifest in
            manifest.deletedAt = now
            manifest.replacedBy = ReplacedContent(entryID: id, contentID: contentID, kind: link.kind.opposite, committed: false)
        }
        try flush(staged.appendingPathComponent("manifest.json"))
        try trimStep?(.originalStaged)

        let moved = libraryURL.appendingPathComponent("\(name).parola", isDirectory: true)
        try fm.moveItem(at: staged, to: moved)
        listed = moved
        bundleNames?.insert(moved.lastPathComponent)
        try trimStep?(.originalListed)

        let next = scratch.appendingPathComponent("new.parola", isDirectory: true)
        try stage(copy, to: next, holdingPicture: picture)
        var restored = copyManifest
        restored.title = manifest.title
        restored.titleSource = manifest.titleSource
        restored.folderID = manifest.folderID
        restored.labels = manifest.labels
        restored.pinned = manifest.pinned
        restored.category = manifest.category
        restored.createdAt = manifest.createdAt
        restored.lastOpenedAt = manifest.lastOpenedAt
        restored.deliveries = manifest.deliveries
        restored.updatedAt = now
        restored.deletedAt = nil
        restored.replacedBy = nil
        restored.contentID = contentID
        if link.kind == .afterTrim { restored.trimmed?.originalEntryID = name }
        try ParolaDocument.updateManifest(at: next) { $0 = restored }
        try flush(next.appendingPathComponent("manifest.json"))
        try trimStep?(.newStaged)

        try Self.swap(next, live)
        swapped = true
        try afterSwap()

        if (try? ParolaDocument.updateManifest(at: moved) { $0.replacedBy?.committed = true }) != nil {
            try? fm.removeItem(at: scratch)
        }
        var movedManifest = manifest
        movedManifest.deletedAt = now
        movedManifest.replacedBy = ReplacedContent(entryID: id, contentID: contentID, kind: link.kind.opposite, committed: true)
        return RestoreOutcome(
            entry: LibraryEntry(id: id, bundleURL: live, manifest: restored),
            replaced: LibraryEntry(id: name, bundleURL: moved, manifest: movedManifest)
        )
    }

    /// Settles what a trim or a restore cut short, for the owner at launch before anything else reads the library. A
    /// copy still waiting for its swap is dropped when its entry carries other content, since it then matches the entry;
    /// otherwise the swap happened, or the entry is gone, and the copy is kept. Then the trim scratch goes. True when
    /// there was anything to settle.
    @discardableResult
    public func finishInterruptedReplacements() async -> Bool {
        guard role == .owner else { return false }
        let url = libraryURL
        guard await offActorIO({ Self.settleReplacements(in: url) }) else { return false }
        invalidateListCaches()
        bundleNames = nil
        return true
    }

    /// A run's scratch stays until the copy its swap listed is marked, so a library with none has nothing to settle.
    nonisolated static func settleReplacements(in libraryURL: URL) -> Bool {
        let fm = FileManager.default
        let scratch = libraryURL.appendingPathComponent(trimFolderName, isDirectory: true)
        guard let runs = try? fm.contentsOfDirectory(atPath: scratch.path), !runs.isEmpty else {
            rmdir(scratch.path)
            return false
        }
        var settled = true
        let names = (try? fm.contentsOfDirectory(atPath: libraryURL.path)) ?? []
        for name in names where name.hasSuffix(".parola") {
            let copy = libraryURL.appendingPathComponent(name, isDirectory: true)
            guard let manifest = manifest(at: copy), manifest.deletedAt != nil,
                  let link = manifest.replacedBy, !link.committed else { continue }
            let live = libraryURL.appendingPathComponent("\(link.entryID).parola", isDirectory: true)
            if let entry = Self.manifest(at: live), entry.contentID != link.contentID {
                if (try? fm.removeItem(at: copy)) == nil { settled = false }
            } else if (try? ParolaDocument.updateManifest(at: copy) { $0.replacedBy?.committed = true }) == nil {
                settled = false
            }
        }
        if settled { try? fm.removeItem(at: scratch) }
        return true
    }

    private nonisolated static func manifest(at bundleURL: URL) -> ParolaDocument.Manifest? {
        guard let data = try? Data(contentsOf: bundleURL.appendingPathComponent("manifest.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ParolaDocument.Manifest.self, from: data)
    }

    /// The Recently Deleted copies made from the entry by a trim or a restore, newest first.
    public func replacedCopies(of id: LibraryEntry.ID) async -> [LibraryEntry] {
        await listDeleted().filter { $0.replacedBy?.entryID == id }
    }

    /// Deletes the audio of every Recently Deleted copy made from the entry, so deleting its audio leaves none behind.
    @discardableResult
    public func deleteAudioOfReplacedCopies(of id: LibraryEntry.ID, at now: Date = Date()) async -> [LibraryEntry.ID] {
        var done: [LibraryEntry.ID] = []
        for copy in await replacedCopies(of: id) where copy.manifest.audioDeletedAt == nil {
            await beginMutation(of: copy.id)
            defer { endMutation(of: copy.id) }
            guard let current = try? makeEntry(bundleURL: copy.bundleURL).manifest, current.deletedAt != nil,
                  current.replacedBy?.entryID == id, current.audioDeletedAt == nil else { continue }
            guard (try? ParolaDocument.updateManifest(at: copy.bundleURL, transform: { manifest in
                manifest.audioDeletedAt = now
                manifest.audioFilename = nil
            })) != nil else { continue }
            await offActorIO { Self.removeMedia(in: copy.bundleURL) }
            _ = try? recacheEntry(at: copy.bundleURL)
            done.append(copy.id)
        }
        return done
    }

    nonisolated static func volumeSupport(at url: URL) -> (swap: Bool, clone: Bool) {
        let values = try? url.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeSupportsFileCloningKey])
        return (values?.volumeSupportsSwapRenaming == true, values?.volumeSupportsFileCloning == true)
    }

    /// A clone shares its blocks with the bundle; a failed one is copied, without the media when `leavingMedia`, unless it holds a picture.
    private func stage(_ bundle: URL, to target: URL, leavingMedia: Bool = false, holdingPicture: Bool = false) throws {
        if !copiesBundles, clonefile(bundle.path, target.path, 0) == 0 { return }
        if holdingPicture { throw TrimRefusal.volumeCannotClone }
        let fm = FileManager.default
        try? fm.removeItem(at: target)
        if leavingMedia {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            for name in try fm.contentsOfDirectory(atPath: bundle.path) where !Self.isMediaFileName(name) {
                try fm.copyItem(at: bundle.appendingPathComponent(name), to: target.appendingPathComponent(name))
            }
        } else {
            try fm.copyItem(at: bundle, to: target)
        }
        for file in Self.files(in: target) { try flush(file) }
    }

    private nonisolated static func files(in folder: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        return (walker?.allObjects ?? []).compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private func flush(_ file: URL) throws {
        didFlush?(file)
        try DiskFlush.flush(file)
    }

    private nonisolated static func swap(_ staged: URL, _ live: URL) throws {
        guard renamex_np(staged.path, live.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private nonisolated static func bytes(of bundle: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    private nonisolated static func encodedTranscript(_ transcript: Transcript) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(transcript)
    }
}
