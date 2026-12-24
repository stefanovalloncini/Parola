import AVFoundation
import Foundation
import ParolaCore

private let recoveryFileQueue = DispatchQueue(label: "app.parola.recovery-file")

/// What was in flight when Parola last quit: the source of a file transcription, or the
/// confirmed segments of a streaming recording, checkpointed every ~30s.
struct RecoveryCheckpoint: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case fileTranscription
        case recording
        /// A meeting's mic track that couldn't be folded in, waiting beside the entry its take was saved as.
        case micTrack
        /// A take's full transcription still to come, beside the entry that holds its live text.
        case livePass
    }

    /// Names the checkpoint's file; one written before the field gets a fresh id when it is read.
    var id: UUID
    var kind: Kind
    var startedAt: Date
    var modelName: String
    var sourceURL: URL?
    var language: String?
    var segments: [TranscriptSegment]
    var audioURL: URL?
    var title: String?
    /// Nil in a file written before the field, which a restored take reads as a microphone take.
    var source: EntrySource?
    /// Nil in a file written before the field, which a restored take files as a transcription.
    var category: EntryCategory?
    /// The instance that wrote it; nil in a file from a build before owners, which a launch judges by how recently its take was written.
    var owner: String?
    /// A meeting's microphone track, recorded beside `audioURL` until the take stops and the two become one file.
    var companionAudioURL: URL?
    /// How far into `audioURL` the microphone track's first sample sits.
    var companionStartOffset: TimeInterval?
    /// The microphone track stopped before the take did, so the fold never stretches it.
    var companionStopped: Bool?
    /// Mixes of the microphone track that failed.
    var companionFailedMixes: Int?
    /// The entry a waiting mic track goes into, the one a full transcription is owed to, or the one that couldn't take the lines typed after its take was saved.
    var entryID: String?
    /// A title the user typed for the take; nil while it has its generated name.
    var typedTitle: String?
    /// The moments marked in the take, as its session holds them.
    var markers: [TimeInterval]?
    /// The markers' labels, one per marker; nil in a file written before the field, or when no marker has one.
    var markerLabels: [String?]?
    /// The folder the take was started in, kept so a recovered take lands there too.
    var folderID: UUID?
    /// What was written about the take while it ran; nil when nothing was.
    var notes: [TakeNote]?
    /// The take saves its audio without a transcript, so an entry found untranscribed is left that way; nil in a file written before the field.
    var savesAudioOnly: Bool?
    /// The names the live text's speakers were given, for the full transcription to carry over.
    var liveNaming: LiveSpeakerNaming?
    /// The full transcription's options as the take's Stop set them, encoded; nil in a file written before the field.
    var runOptions: Data?
    /// Launches that started this full transcription and ended neither with it nor with a quit.
    var launches: Int?

    init(
        kind: Kind,
        startedAt: Date,
        modelName: String,
        sourceURL: URL? = nil,
        language: String? = nil,
        segments: [TranscriptSegment] = [],
        audioURL: URL? = nil,
        title: String? = nil,
        source: EntrySource? = nil,
        category: EntryCategory? = nil,
        owner: String? = nil,
        companionAudioURL: URL? = nil,
        companionStartOffset: TimeInterval? = nil,
        companionStopped: Bool? = nil,
        companionFailedMixes: Int? = nil,
        entryID: String? = nil,
        annotations: AppModel.TakeAnnotations? = nil,
        savesAudioOnly: Bool? = nil,
        liveNaming: LiveSpeakerNaming? = nil,
        options: TranscriptionOptions? = nil,
        id: UUID = UUID()
    ) {
        self.id = id
        self.category = category
        self.owner = owner
        self.kind = kind
        self.startedAt = startedAt
        self.modelName = modelName
        self.sourceURL = sourceURL
        self.language = language
        self.segments = segments
        self.audioURL = audioURL
        self.title = title
        self.source = source
        self.companionAudioURL = companionAudioURL
        self.companionStartOffset = companionStartOffset
        self.companionStopped = companionStopped
        self.companionFailedMixes = companionFailedMixes
        self.entryID = entryID
        self.typedTitle = annotations?.typedTitle
        self.markers = annotations.flatMap { $0.markers.isEmpty ? nil : $0.markers }
        self.markerLabels = annotations.flatMap { $0.markerLabels.isEmpty ? nil : $0.markerLabels }
        self.folderID = annotations?.folderID
        self.notes = annotations.flatMap { $0.notes.isEmpty ? nil : $0.notes }
        self.savesAudioOnly = savesAudioOnly
        self.liveNaming = liveNaming
        self.runOptions = options.flatMap { try? JSONEncoder().encode($0) }
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        modelName = try c.decode(String.self, forKey: .modelName)
        sourceURL = try c.decodeIfPresent(URL.self, forKey: .sourceURL)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        segments = try c.decode([TranscriptSegment].self, forKey: .segments)
        audioURL = try c.decodeIfPresent(URL.self, forKey: .audioURL)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        source = try c.decodeIfPresent(EntrySource.self, forKey: .source)
        category = try c.decodeIfPresent(EntryCategory.self, forKey: .category)
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
        companionAudioURL = try c.decodeIfPresent(URL.self, forKey: .companionAudioURL)
        companionStartOffset = try c.decodeIfPresent(TimeInterval.self, forKey: .companionStartOffset)
        companionStopped = try c.decodeIfPresent(Bool.self, forKey: .companionStopped)
        companionFailedMixes = try c.decodeIfPresent(Int.self, forKey: .companionFailedMixes)
        entryID = try c.decodeIfPresent(String.self, forKey: .entryID)
        typedTitle = try c.decodeIfPresent(String.self, forKey: .typedTitle)
        markers = try c.decodeIfPresent([TimeInterval].self, forKey: .markers)
        markerLabels = try c.decodeIfPresent([String?].self, forKey: .markerLabels)
        folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        notes = try? c.decodeIfPresent([TakeNote].self, forKey: .notes)
        savesAudioOnly = try c.decodeIfPresent(Bool.self, forKey: .savesAudioOnly)
        liveNaming = try? c.decodeIfPresent(LiveSpeakerNaming.self, forKey: .liveNaming)
        runOptions = try? c.decodeIfPresent(Data.self, forKey: .runOptions)
        launches = try? c.decodeIfPresent(Int.self, forKey: .launches)
    }

    /// What the take's session held for its entry, which a recovered take lands with as its own landing would have.
    var annotations: AppModel.TakeAnnotations {
        AppModel.TakeAnnotations(
            typedTitle: typedTitle, markers: markers ?? [], markerLabels: markerLabels ?? [], notes: notes ?? [], folderID: folderID
        )
    }

    var hasNotes: Bool { notes?.isEmpty == false }

    var options: TranscriptionOptions? {
        runOptions.flatMap { try? JSONDecoder().decode(TranscriptionOptions.self, from: $0) }
    }

    /// A take by its title, a file by its name; a link by the video's title, or the link itself before the title was known.
    var sourceName: String? {
        guard let sourceURL else { return nil }
        guard sourceURL.isFileURL else { return title ?? sourceURL.absoluteString }
        return title ?? sourceURL.lastPathComponent
    }

    /// A recorded take rather than a file or link the user opened: its audio exists nowhere else.
    var isTake: Bool {
        kind == .recording || (title != nil && sourceURL?.isFileURL == true)
    }

    /// The files on disk it points at, as resolved paths; the take's own file comes first.
    var referencedPaths: [String] {
        [sourceURL, audioURL, companionAudioURL].compactMap { $0?.isFileURL == true ? $0?.resolvingSymlinksInPath().path : nil }
    }

    /// The microphone track it carries, and where that starts in the take.
    var micTrack: StoppedMicTrack? {
        companionAudioURL.map {
            StoppedMicTrack(
                file: $0, offset: companionStartOffset ?? 0, stoppedEarly: companionStopped ?? false, failedMixes: companionFailedMixes ?? 0
            )
        }
    }

    /// The same checkpoint once the microphone track is in the take's file, which may have moved to `file`.
    func foldingMicTrack(into file: URL) -> RecoveryCheckpoint {
        var folded = self
        if kind == .recording { folded.audioURL = file } else { folded.sourceURL = file }
        folded.companionAudioURL = nil
        folded.companionStartOffset = nil
        folded.companionStopped = nil
        folded.companionFailedMixes = nil
        return folded
    }
}

extension AppModel {

    /// One file per take or run, so ending one never removes another's.
    var recoveryDirectoryURL: URL {
        library.libraryURL.appendingPathComponent("recovery", isDirectory: true)
    }

    /// Where each running instance keeps the lock that says its checkpoints are live.
    var recoveryOwnersDirectoryURL: URL {
        recoveryDirectoryURL.appendingPathComponent("owners", isDirectory: true)
    }

    /// Where the one checkpoint lived before each run had its own; a launch moves it into the directory.
    var legacyRecoveryFileURL: URL {
        library.libraryURL.appendingPathComponent("recovery.json")
    }

    func recoveryFileURL(for id: UUID) -> URL {
        recoveryDirectoryURL.appendingPathComponent("\(id.uuidString).json")
    }

    /// The checkpoint file of the run in flight, while there is one.
    var activeRecoveryFileURL: URL? {
        activeRecoveryGeneration.flatMap { recoveryFileIDs[$0] }.map(recoveryFileURL(for:))
    }

    /// Every checkpoint on disk, the legacy file included.
    var recoveryCheckpointFiles: [URL] {
        let listed = (try? FileManager.default.contentsOfDirectory(at: recoveryDirectoryURL, includingPropertiesForKeys: nil)) ?? []
        let checkpoints = listed.filter { $0.pathExtension == "json" }
        guard FileManager.default.fileExists(atPath: legacyRecoveryFileURL.path) else { return checkpoints }
        return checkpoints + [legacyRecoveryFileURL]
    }

    /// A take whose mic track is still waiting to be folded in carries it, so a crash during the run keeps the pair; a take's title and markers go with it too.
    @discardableResult
    func beginFileTranscribeRecovery(
        sourceURL: URL, title: String? = nil, source: EntrySource = .file, category: EntryCategory? = nil,
        annotations: TakeAnnotations? = nil
    ) -> Int {
        let generation = beginRecoveryGeneration()
        recordingRecoveryStartedAt = nil
        let mic = pendingMicTracks[sourceURL]
        writeRecoveryFile(generation: generation, RecoveryCheckpoint(
            kind: .fileTranscription,
            startedAt: Date(),
            modelName: settings.selectedModel,
            sourceURL: sourceURL,
            title: title,
            source: source,
            category: category,
            companionAudioURL: mic?.file,
            companionStartOffset: mic?.offset,
            companionStopped: mic?.stoppedEarly,
            companionFailedMixes: mic?.failedMixes,
            annotations: annotations
        ))
        return generation
    }

    @discardableResult
    func beginRecordingRecovery() -> Int {
        let generation = beginRecoveryGeneration()
        recordingRecoveryStartedAt = Date()
        return generation
    }

    private func beginRecoveryGeneration() -> Int {
        recoveryGeneration += 1
        activeRecoveryGeneration = recoveryGeneration
        recoveryFileIDs[recoveryGeneration] = UUID()
        return recoveryGeneration
    }

    /// A checkpoint read at launch joins the live ones without becoming active, so the save that keeps its take can end it.
    func adoptRecovery(_ checkpoint: RecoveryCheckpoint) -> Int {
        recoveryGeneration += 1
        recoveryFileIDs[recoveryGeneration] = checkpoint.id
        recoveryCheckpoints[recoveryGeneration] = checkpoint
        return recoveryGeneration
    }

    func writeRecordingCheckpoint() {
        let generation = activeTake.map(\.recovery) ?? activeRecoveryGeneration
        let startedAt = activeTake.map(\.recoveryStartedAt) ?? recordingRecoveryStartedAt
        guard let generation, let startedAt else { return }
        let segments = activeTakeHasLiveText ? [] : liveSegments
        let given = annotations(of: activeTake?.id)
        guard !segments.isEmpty || liveRecordingAudioURL != nil || !given.notes.isEmpty else { return }
        writeRecoveryFile(generation: generation, RecoveryCheckpoint(
            kind: .recording,
            startedAt: startedAt,
            modelName: settings.selectedModel,
            language: settings.selectedLanguage,
            segments: segments,
            audioURL: liveRecordingAudioURL,
            source: activeTake?.source.entrySource ?? pendingRecordingSource,
            category: activeTake?.category,
            companionAudioURL: liveCompanionAudioURL,
            companionStartOffset: liveCompanionAudioURL == nil ? nil : liveCompanionStartOffset,
            companionStopped: liveCompanionAudioURL == nil ? nil : micTrack?.stoppedEarly,
            annotations: given,
            savesAudioOnly: activeTake?.savesAudioOnly == true ? true : nil
        ))
    }

    /// A mic track whose take is in the library now waits in a record of its own, which the next launch folds into that entry; false when the record didn't reach the disk.
    @discardableResult
    func keepMicTrack(_ mic: StoppedMicTrack, forEntry entryID: LibraryEntry.ID) async -> Bool {
        // The mic's side was never transcribed: the entry's audio is its only copy.
        audioRemoval.keepAudio(of: entryID)
        micTracksArriving[entryID, default: 0] += 1
        defer {
            let left = (micTracksArriving[entryID] ?? 1) - 1
            micTracksArriving[entryID] = left > 0 ? left : nil
        }
        armTakeFileHeartbeat()
        recoveryGeneration += 1
        let generation = recoveryGeneration
        recoveryFileIDs[generation] = UUID()
        let write = writeRecoveryFile(generation: generation, RecoveryCheckpoint(
            kind: .micTrack,
            startedAt: Date(),
            modelName: "",
            companionAudioURL: mic.file,
            companionStartOffset: mic.offset,
            companionStopped: mic.stoppedEarly,
            companionFailedMixes: mic.failedMixes,
            entryID: entryID
        ))
        let landed = await write?.value ?? false
        await beforeMicTrackRecorded?()
        micTrackRecords[entryID] = MicTrackRecord(generation: generation, mic: mic)
        return landed
    }

    /// A full transcription that waits or runs has a checkpoint until it lands or is given up, so the next launch finishes what a quit or a crash cut off.
    func keepLivePass(_ pass: LivePass) -> Int {
        recoveryGeneration += 1
        let generation = recoveryGeneration
        recoveryFileIDs[generation] = UUID()
        writeRecoveryFile(generation: generation, RecoveryCheckpoint(
            kind: .livePass,
            startedAt: Date(),
            modelName: pass.options.model ?? settings.selectedModel,
            language: pass.options.language,
            entryID: pass.entryID,
            liveNaming: pass.naming,
            options: pass.options
        ))
        return generation
    }

    /// The take's own checkpoint went with its save, so lines typed since that its entry couldn't take get one of their own, which the next launch saves as an entry; no lines means they are all in.
    func keepLateNotes(_ lines: [TakeNote], of session: RecordingSession, missingFrom entryID: LibraryEntry.ID) async {
        let earlier = recoveryCheckpoints.filter { $0.value.kind == .recording && $0.value.entryID == entryID }.map(\.key)
        if !lines.isEmpty {
            recoveryGeneration += 1
            let generation = recoveryGeneration
            recoveryFileIDs[generation] = UUID()
            let write = writeRecoveryFile(generation: generation, RecoveryCheckpoint(
                kind: .recording,
                startedAt: session.startedAt ?? session.titleDate,
                modelName: "",
                source: session.source.entrySource,
                category: session.category,
                entryID: entryID,
                annotations: TakeAnnotations(
                    typedTitle: session.titleSource == .user ? session.title : nil, notes: lines, folderID: session.folderID
                )
            ))
            guard await write?.value == true else { return }
        }
        for generation in earlier { endRecovery(generation) }
    }

    /// Rewrites a live checkpoint from what it last said, and waits until the new one is on disk.
    func rewriteRecoveryCheckpoint(_ generation: Int, _ change: (inout RecoveryCheckpoint) -> Void) async {
        guard recoveryCheckpoints[generation] != nil else { return }
        changeRecoveryCheckpoint(generation, change)
        await pendingRecoveryWrite?.value
    }

    /// The same rewrite, queued behind the checkpoints before it.
    func changeRecoveryCheckpoint(_ generation: Int, _ change: (inout RecoveryCheckpoint) -> Void) {
        guard var checkpoint = recoveryCheckpoints[generation] else { return }
        change(&checkpoint)
        writeRecoveryFile(generation: generation, checkpoint)
    }

    /// Deletes that run's checkpoint unless a take's run or save still needs it; other runs' checkpoints stay.
    func endRecovery(_ generation: Int) {
        guard !recoveryHeldByTake.contains(generation) else { return }
        if generation == activeRecoveryGeneration {
            activeRecoveryGeneration = nil
            recordingRecoveryStartedAt = nil
        }
        recoveryCheckpoints[generation] = nil
        guard let id = recoveryFileIDs.removeValue(forKey: generation) else { return }
        deleteCheckpointFiles(id)
    }

    /// A file or link run's checkpoint goes once its entry is saved. A save that fails as Parola quits leaves it for the next launch, since nobody is there to read why.
    func endRecovery(_ generation: Int, onceSaved saving: Task<LibraryEntry, any Error>) {
        recoveryHeldByTake.insert(generation)
        trackTakeWork { [weak self] in
            let saved = (try? await saving.value) != nil
            guard let self else { return }
            recoveryHeldByTake.remove(generation)
            if saved || !quitPending { endRecovery(generation) }
        }
    }

    /// Deletes a checkpoint under its own name and wherever it was read from, so a move that failed can't keep it alive.
    private func deleteCheckpointFiles(_ id: UUID) {
        let files = [recoveryFileURL(for: id), recoveryLoadedFiles.removeValue(forKey: id)].compactMap { $0 }
        // Synchronous on the same queue the writes use: a checkpoint already queued must land
        // before this delete, or it resurrects the prompt after the recording stopped.
        recoveryFileQueue.sync {
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }

    func endActiveRecovery() {
        guard let active = activeRecoveryGeneration else { return }
        endRecovery(active)
    }

    /// A take whose save failed: its checkpoint stays for the next launch, out of reach of the cleanup the next take runs.
    func keepForNextLaunch(_ generation: Int) {
        guard generation == activeRecoveryGeneration else { return }
        activeRecoveryGeneration = nil
        recordingRecoveryStartedAt = nil
    }

    /// The write's task answers whether the checkpoint reached the disk.
    @discardableResult
    private func writeRecoveryFile(generation: Int, _ checkpoint: RecoveryCheckpoint) -> Task<Bool, Never>? {
        guard let id = recoveryFileIDs[generation] else { return nil }
        checkpointWrites += 1
        var checkpoint = checkpoint
        checkpoint.id = id
        checkpoint.owner = recoveryOwner?.id
        recoveryCheckpoints[generation] = checkpoint
        let url = recoveryFileURL(for: id)
        let directory = recoveryDirectoryURL
        let earlier = pendingRecoveryWrite
        let write = Task { [weak self, checkpoint] () -> Bool in
            // In the order they were made: an earlier checkpoint landing last would drop what a later one added.
            await earlier?.value
            let data: Data
            do {
                data = try await OffMain.io { try JSONEncoder().encode(checkpoint) }
            } catch {
                ParolaLog.error(.appRecovery, "recovery checkpoint could not be encoded", [.error: .error(error)])
                return false
            }
            // Re-check after the encode: the run may have ended meanwhile, and a late
            // write would resurrect a stale recovery prompt on the next launch.
            guard let self, self.recoveryFileIDs[generation] == id else { return false }
            // Queued in the same main-actor step as the check above, so an endRecovery
            // that lands after it still drains this write before deleting the file.
            let failure = await withCheckedContinuation { (continuation: CheckedContinuation<(any Error)?, Never>) in
                recoveryFileQueue.async {
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try data.write(to: url, options: .atomic)
                        continuation.resume(returning: nil)
                    } catch {
                        continuation.resume(returning: error)
                    }
                }
            }
            if let failure { ParolaLog.error(.appRecovery, "recovery checkpoint could not be written", [.error: .error(failure)]) }
            return failure == nil
        }
        pendingRecoveryWrite = Task { _ = await write.value }
        return write
    }

    // MARK: - Recording watch

    func startRecordingWatch(checkpoints: Bool) {
        recordingWatchTask?.cancel()
        let clock = clock
        recordingWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(1), clock: clock)
                if Task.isCancelled { return }
                guard let self else { return }
                await self.checkRecordingDiskSpace()
                if checkpoints { self.writeRecordingCheckpoint() }
            }
        }
    }

    func stopRecordingWatch() {
        recordingWatchTask?.cancel()
        recordingWatchTask = nil
        if recordingDiskSpaceLow { recordingDiskSpaceLow = false }
    }

    // MARK: - Launch offer

    /// Offers the newest checkpoint an instance left behind; older takes go to the library quietly, and a running instance's are left alone.
    func loadPendingRecovery() {
        let owners = recoveryOwnersDirectoryURL
        RecoveryOwner.removeDeadLocks(in: owners)
        var found: [RecoveryCheckpoint] = []
        var waiting: [RecoveryCheckpoint] = []
        var owedPasses: [RecoveryCheckpoint] = []
        var live = Set<String>()
        for file in recoveryCheckpointFiles {
            guard let data = try? Data(contentsOf: file),
                  let checkpoint = try? JSONDecoder().decode(RecoveryCheckpoint.self, from: data) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            if let owner = checkpoint.owner, owner != recoveryOwner?.id, RecoveryOwner.isAlive(owner, in: owners) {
                live.formUnion(checkpoint.referencedPaths)
                continue
            }
            // Written by a build before owners: a take written in the last two minutes may still be recording there.
            if checkpoint.owner == nil, isStillBeingWritten(checkpoint, now: Date()) {
                live.formUnion(checkpoint.referencedPaths)
                continue
            }
            let restorable = Self.isRestorable(checkpoint)
            guard restorable || (checkpoint.isTake && checkpoint.hasNotes) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            var claimed = checkpoint
            claimed.owner = recoveryOwner?.id
            settleCheckpointFile(claimed, at: file)
            guard restorable else {
                keepRecoveredNotes(claimed)
                continue
            }
            switch claimed.kind {
            case .micTrack: waiting.append(claimed)
            case .livePass: owedPasses.append(claimed)
            case .fileTranscription, .recording: found.append(claimed)
            }
        }
        found = collapsingShared(found)
        recoveryReferencedFiles = live.union((found + waiting).flatMap(\.referencedPaths))
        foldWaitingMicTracks(waiting)
        for checkpoint in owedPasses { _ = adoptRecovery(checkpoint) }
        resumeLivePasses()
        guard let newest = found.max(by: { $0.startedAt < $1.startedAt }) else { return }
        for older in found where older.id != newest.id {
            keepRecoveredTake(older, releasingReferencesWhenSaved: true)
        }
        ParolaLog.notice(
            .appRecovery, "recovery checkpoint offered for \(newest.kind)",
            [.count: .int(newest.segments.count)]
        )
        pendingRecovery = newest
    }

    /// Checkpoints that point at the same file, a take's capture and its transcription say, come down to the newest.
    private func collapsingShared(_ checkpoints: [RecoveryCheckpoint]) -> [RecoveryCheckpoint] {
        var newest: [String: RecoveryCheckpoint] = [:]
        var kept: [RecoveryCheckpoint] = []
        for checkpoint in checkpoints.sorted(by: { $0.startedAt > $1.startedAt }) {
            guard let file = checkpoint.referencedPaths.first else {
                kept.append(checkpoint)
                continue
            }
            if newest[file] == nil {
                newest[file] = checkpoint
                kept.append(checkpoint)
            } else {
                removeRecoveryFile(of: checkpoint)
            }
        }
        return kept
    }

    /// The entry already holding these exact bytes, when a crash came after the save but before its checkpoint went.
    func entryHolding(_ audio: URL) async -> LibraryEntry? {
        guard let digest = await SourceDigest.digest(of: audio) else { return nil }
        return await library.findEntry(digest: digest)
    }

    /// Whether the library, Recently Deleted included, already holds these exact bytes.
    func libraryHolds(_ audio: URL) async -> Bool {
        guard let digest = await SourceDigest.digest(of: audio) else { return false }
        return await library.hasEntry(digest: digest)
    }

    /// A take's working file written in the last two minutes: a live recording, as far as a checkpoint with no owner can tell.
    private func isStillBeingWritten(_ checkpoint: RecoveryCheckpoint, now: Date) -> Bool {
        checkpoint.referencedPaths.contains { path in
            let url = URL(fileURLWithPath: path)
            guard isInflightFile(url),
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            // A date still to come was set by a clock that was wrong, not by a write going on now.
            return abs(now.timeIntervalSince(modified)) < 2 * 60
        }
    }

    /// Claims a checkpoint for this instance, under its own name: the legacy recovery.json moves into the directory.
    private func settleCheckpointFile(_ checkpoint: RecoveryCheckpoint, at file: URL) {
        let target = recoveryFileURL(for: checkpoint.id)
        if file.standardizedFileURL.path != target.standardizedFileURL.path { recoveryLoadedFiles[checkpoint.id] = file }
        do {
            try FileManager.default.createDirectory(at: recoveryDirectoryURL, withIntermediateDirectories: true)
            try JSONEncoder().encode(checkpoint).write(to: target, options: .atomic)
            if file.standardizedFileURL.path != target.standardizedFileURL.path {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            ParolaLog.error(.appRecovery, "a recovery checkpoint could not be moved", [.error: .error(error)])
        }
    }

    /// The offer is answered: what it points at is no longer held back from the sweep or from release.
    private func answerRecoveryOffer(_ checkpoint: RecoveryCheckpoint) {
        pendingRecovery = nil
        recoveryReferencedFiles.subtract(checkpoint.referencedPaths)
    }

    /// The offer is settled: its own file goes, whatever else is on disk.
    func removeRecoveryFile(of checkpoint: RecoveryCheckpoint) {
        deleteCheckpointFiles(checkpoint.id)
    }

    private nonisolated static func isRestorable(_ checkpoint: RecoveryCheckpoint) -> Bool {
        switch checkpoint.kind {
        case .fileTranscription:
            guard let url = checkpoint.sourceURL else { return false }
            guard url.isFileURL else { return url.isWebLink }
            return FileManager.default.fileExists(atPath: url.path)
        case .recording:
            if !checkpoint.segments.isEmpty { return true }
            guard let audioURL = checkpoint.audioURL else { return false }
            return FileManager.default.fileExists(atPath: audioURL.path)
        case .micTrack:
            guard checkpoint.entryID != nil, let mic = checkpoint.companionAudioURL else { return false }
            return FileManager.default.fileExists(atPath: mic.path)
        case .livePass:
            return checkpoint.entryID != nil
        }
    }

    func acceptPendingRecovery() {
        guard let checkpoint = pendingRecovery else { return }
        // Restoring takes over the screen a take in progress is using; the offer waits until the take ends.
        guard !recordingActive else {
            exportNotice = ExportNotice(
                message: String(localized: "Finish the recording first. Parola offers the recovered one again when it ends."),
                failures: [],
                folder: nil,
                tone: .info,
                whileTakeRuns: true
            )
            return
        }
        answerRecoveryOffer(checkpoint)
        switch checkpoint.kind {
        case .fileTranscription:
            guard let url = checkpoint.sourceURL else {
                removeRecoveryFile(of: checkpoint)
                return
            }
            guard url.isFileURL else {
                removeRecoveryFile(of: checkpoint)
                transcribeYouTube(urlString: url.absoluteString)
                return
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                removeRecoveryFile(of: checkpoint)
                startRestoredArrivals()
                return
            }
            if let title = checkpoint.title {
                // A recorded take mid-transcription when the app died: the take path keeps
                // its title and saves the audio if this run fails too.
                Task { [weak self] in
                    guard let self else { return }
                    if let entry = await self.entryHolding(url) {
                        if await self.keepMicTrack(of: checkpoint, forEntry: entry.id) { self.removeRecoveryFile(of: checkpoint) }
                        await self.openRecoveredEntry(entry)
                        return
                    }
                    let adopted = self.adoptRecovery(checkpoint)
                    let folded = await self.foldRecoveredMicTrack(
                        checkpoint, audio: url, generation: adopted, notifies: true, wantsEngineInput: self.engineNeedsMonoMix()
                    )
                    if folded.stopped { return }
                    self.startTakeTask { [weak self] in
                        await self?.transcribeRecordedTake(
                            url: folded.audio, engineInput: folded.engineInput, title: title, source: checkpoint.source ?? .microphone,
                            category: checkpoint.category ?? .transcription, replacing: adopted, annotations: checkpoint.annotations
                        )
                    }
                }
            } else {
                removeRecoveryFile(of: checkpoint)
                transcribe(fileURL: url)
            }
        case .recording:
            restoreRecoveredRecording(checkpoint)
        case .micTrack, .livePass:
            break
        }
    }

    /// Not Now, Escape or a prompt closed unanswered: a take is kept in the library, a file or link is simply not offered again.
    func declinePendingRecovery() {
        guard let checkpoint = pendingRecovery else { return }
        answerRecoveryOffer(checkpoint)
        startRestoredArrivals()
        keepRecoveredTake(checkpoint, releasingReferencesWhenSaved: false)
    }

    /// The prompt's Discard, once confirmed: the only answer that deletes a take.
    func discardPendingRecovery() {
        guard let checkpoint = pendingRecovery else { return }
        answerRecoveryOffer(checkpoint)
        startRestoredArrivals()
        removeRecoveryFile(of: checkpoint)
        let files = [checkpoint.audioURL, checkpoint.sourceURL, checkpoint.companionAudioURL].compactMap { $0 }
        for file in files where isInflightFile(file) {
            try? FileManager.default.removeItem(at: file)
        }
        if let mic = checkpoint.companionAudioURL, isInflightFile(mic) { try? FileManager.default.removeItem(at: MicTrackNote.url(for: mic)) }
    }

    /// A take whose recording is gone still has what was written about it, which goes to the library without a question.
    private func keepRecoveredNotes(_ checkpoint: RecoveryCheckpoint) {
        let category = checkpoint.category ?? .transcription
        saveTake(
            Transcript(segments: [], language: checkpoint.language ?? "auto", modelName: ""), audio: nil,
            title: Self.recoveredRecordingTitle(startedAt: checkpoint.startedAt, category: category),
            source: checkpoint.source ?? .microphone, category: category, landingAs: .salvagedTake,
            recovery: adoptRecovery(checkpoint), annotations: checkpoint.annotations
        )
    }

    /// Saves a take without opening it; its checkpoint goes once the entry exists, and a file or link's offer just lapses.
    private func keepRecoveredTake(_ checkpoint: RecoveryCheckpoint, releasingReferencesWhenSaved: Bool) {
        guard checkpoint.isTake else {
            removeRecoveryFile(of: checkpoint)
            return
        }
        let referenced = checkpoint.referencedPaths
        var release: (@MainActor (LibraryEntry) -> Void)?
        if releasingReferencesWhenSaved {
            release = { [weak self] _ in self?.recoveryReferencedFiles.subtract(referenced) }
        }
        let alreadySaved: @MainActor () -> Void = { [weak self] in
            self?.removeRecoveryFile(of: checkpoint)
            if releasingReferencesWhenSaved { self?.recoveryReferencedFiles.subtract(referenced) }
        }
        switch checkpoint.kind {
        case .fileTranscription:
            guard let url = checkpoint.sourceURL, let title = checkpoint.title,
                  FileManager.default.fileExists(atPath: url.path) else {
                removeRecoveryFile(of: checkpoint)
                return
            }
            Task { [weak self] in
                guard let self else { return }
                guard await !self.libraryHolds(url) else {
                    if let entry = await self.entryHolding(url), await !self.keepMicTrack(of: checkpoint, forEntry: entry.id) { return }
                    return alreadySaved()
                }
                let generation = self.adoptRecovery(checkpoint)
                let folded = await self.foldRecoveredMicTrack(checkpoint, audio: url, generation: generation, notifies: false)
                if folded.stopped { return }
                self.saveTake(
                    Self.untranscribedTranscript(of: folded.audio, language: checkpoint.language),
                    audio: folded.audio,
                    title: Self.takeTitle(title, suffix: .notTranscribed),
                    source: checkpoint.source ?? .microphone,
                    category: checkpoint.category ?? .transcription,
                    landingAs: .salvagedTake,
                    recovery: generation,
                    annotations: checkpoint.annotations,
                    onSaved: release
                )
            }
        case .recording:
            Task { [weak self] in
                let audioURL = await Self.probedRecordingURL(checkpoint.audioURL)
                guard let self else { return }
                if let audioURL, await self.libraryHolds(audioURL) {
                    if let entry = await self.entryHolding(audioURL), await !self.keepMicTrack(of: checkpoint, forEntry: entry.id) { return }
                    return alreadySaved()
                }
                let generation = self.adoptRecovery(checkpoint)
                var audio = audioURL
                if let audioURL {
                    let folded = await self.foldRecoveredMicTrack(checkpoint, audio: audioURL, generation: generation, notifies: false)
                    if folded.stopped { return }
                    audio = folded.audio
                }
                guard let restored = Self.restoredTranscript(checkpoint, audioURL: audio) else {
                    self.endRecovery(generation)
                    return
                }
                self.saveTake(
                    restored,
                    audio: audio,
                    title: Self.recoveredRecordingTitle(startedAt: checkpoint.startedAt, category: checkpoint.category ?? .transcription),
                    source: checkpoint.source ?? .microphone,
                    category: checkpoint.category ?? .transcription,
                    landingAs: .salvagedTake,
                    recovery: generation,
                    annotations: checkpoint.annotations,
                    onSaved: release
                )
            }
        case .micTrack, .livePass:
            break
        }
    }

    private func restoreRecoveredRecording(_ checkpoint: RecoveryCheckpoint) {
        let pageAtStart = route
        guard checkpoint.audioURL != nil else {
            finishRecordingRestore(checkpoint, audioURL: nil, generation: adoptRecovery(checkpoint), pageAtStart: pageAtStart)
            return
        }
        Task { [weak self] in
            let audioURL = await Self.probedRecordingURL(checkpoint.audioURL)
            guard let self else { return }
            if let audioURL, let entry = await self.entryHolding(audioURL) {
                if await self.keepMicTrack(of: checkpoint, forEntry: entry.id) { self.removeRecoveryFile(of: checkpoint) }
                await self.openRecoveredEntry(entry, transcribes: checkpoint.savesAudioOnly != true)
                return
            }
            let generation = self.adoptRecovery(checkpoint)
            var audio = audioURL
            if let audioURL {
                let folded = await self.foldRecoveredMicTrack(checkpoint, audio: audioURL, generation: generation, notifies: true)
                if folded.stopped { return }
                audio = folded.audio
            }
            self.finishRecordingRestore(checkpoint, audioURL: audio, generation: generation, pageAtStart: pageAtStart)
        }
    }

    /// A recovered take that already has its entry opens that entry, and one saved as audio alone gets transcribed there, unless it was set to wait.
    private func openRecoveredEntry(_ entry: LibraryEntry, transcribes: Bool = true) async {
        defer { startRestoredArrivals() }
        guard (try? await openEntry(entry.id)) != nil else { return }
        if transcribes, transcriptIsUntranscribed { transcribeLoadedEntry() }
    }

    /// A crash can leave the in-flight WAV with a stale header, so a take's audio is attached only when it still opens; probed off-main, since AVAudioFile can block.
    private nonisolated static func probedRecordingURL(_ candidate: URL?) async -> URL? {
        guard let candidate else { return nil }
        return (try? await OffMain.io { Self.readableRecordingURL(candidate) }) ?? nil
    }

    /// What a recording checkpoint holds as a transcript, not transcribed when no words came through; nil when it holds nothing at all.
    nonisolated static func restoredTranscript(_ checkpoint: RecoveryCheckpoint, audioURL: URL?) -> Transcript? {
        guard !checkpoint.segments.isEmpty || audioURL != nil || checkpoint.hasNotes else { return nil }
        return Transcript(
            segments: checkpoint.segments,
            language: checkpoint.language ?? "en",
            modelName: checkpoint.segments.isEmpty ? "" : checkpoint.modelName,
            sourceURL: audioURL,
            durationSeconds: checkpoint.segments.last?.end
        )
    }

    private func finishRecordingRestore(_ checkpoint: RecoveryCheckpoint, audioURL: URL?, generation: Int, pageAtStart: Route) {
        guard let restored = Self.restoredTranscript(checkpoint, audioURL: audioURL) else {
            endRecovery(generation)
            startRestoredArrivals()
            return
        }
        let title = Self.recoveredRecordingTitle(startedAt: checkpoint.startedAt, category: checkpoint.category ?? .transcription)
        clearDerivedArtifacts()
        selectedEntryID = nil
        if let audioURL {
            recordedTake = RecordedTake(file: audioURL, title: checkpoint.typedTitle ?? title, takeID: nil)
            sourceFileURL = audioURL
            installPlayer(for: audioURL)
        } else {
            sourceFileURL = nil
            tearDownPlayer()
        }
        transcript = restored
        if audioURL != nil { adoptLoadedMediaDuration() }
        phase = .ready
        // A page opened while the take was probed is the later word, as in loadEntry.
        if route == pageAtStart { route = .transcript }
        var transcribeWhenSaved: (@MainActor (LibraryEntry) -> Void)?
        // Like an entry already saved (openRecoveredEntry): a take with no words yet is transcribed, unless it was set to save its audio alone.
        if checkpoint.segments.isEmpty, audioURL != nil, checkpoint.savesAudioOnly != true {
            transcribeWhenSaved = { [weak self] entry in
                guard let self, self.selectedEntryID == entry.id, self.transcriptIsUntranscribed else { return }
                self.transcribeLoadedEntry()
            }
        }
        saveTake(
            restored,
            audio: audioURL,
            title: title,
            source: checkpoint.source ?? .microphone,
            category: checkpoint.category ?? .transcription,
            landingAs: .recording,
            recovery: generation,
            annotations: checkpoint.annotations,
            onSaved: transcribeWhenSaved
        )
    }

    nonisolated static func readableRecordingURL(_ url: URL) -> URL? {
        WAVHeaderRepair.makeReadable(url) ? url : nil
    }

    nonisolated static func recoveredRecordingTitle(
        startedAt: Date, category: EntryCategory = .transcription, bundle: Bundle = .main
    ) -> String {
        let title = liveRecordingTitle(category: category, endedAt: startedAt, bundle: bundle)
        return "\(title) \(String(localized: "(recovered)", bundle: bundle))"
    }

    // MARK: - Inflight sweep

    var inflightRecordingsURL: URL {
        library.libraryURL.appendingPathComponent("inflight", isDirectory: true)
    }

    /// A take's working file, as opposed to a user's own file a recovery points at.
    func isInflightFile(_ file: URL) -> Bool {
        file.deletingLastPathComponent().resolvingSymlinksInPath().path
            == inflightRecordingsURL.resolvingSymlinksInPath().path
    }

    /// The working files this session still reads: playing, retrying, recording, transcribing, saving, or offering one back.
    var inflightFilesInUse: Set<String> {
        var readers = [
            sourceFileURL, failedTakeRetry?.audioURL, recording?.failure?.audioURL, liveRecordingAudioURL,
            liveCompanionAudioURL, pendingRecovery?.sourceURL, pendingRecovery?.audioURL, pendingRecovery?.companionAudioURL,
        ]
        if takeRun != nil { readers.append(recordedTake?.file) }
        let waitingMics = pendingMicTracks.values.map(\.file) + micTrackRecords.values.map(\.mic.file)
        let files = readers.compactMap { $0 } + takeFilesBeingSaved.keys + meetingScratchInUse + waitingMics
        let paths = files.map { $0.resolvingSymlinksInPath().path }
        return recoveryReferencedFiles.union(paths)
    }

    func inflightFileInUse(_ file: URL) -> Bool {
        inflightFilesInUse.contains(file.resolvingSymlinksInPath().path)
    }

    /// While a take, a start or a working file is held, marks the files just written once a minute so no instance's sweep takes them; idle, no timer runs.
    func startTakeFileHeartbeat() {
        takeFileScratchObserver = NotificationCenter.default.addObserver(
            forName: RecordingScratch.didHandOutFile, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.armTakeFileHeartbeat() }
        }
        if holdsInflightFile { armTakeFileHeartbeat() }
    }

    var holdsInflightFile: Bool {
        inflightFilesInUse.contains { isInflightFile(URL(fileURLWithPath: $0)) }
    }

    /// Safe to call whenever a hold appears: it restarts the quiet count and starts the timer only if none is running.
    func armTakeFileHeartbeat() {
        takeFileQuietTicks = 0
        guard takeFileHeartbeat == nil else { return }
        let clock = clock
        let id = UUID()
        takeFileHeartbeatID = id
        takeFileHeartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.takeFileHeartbeatTick() == true {
                try? await Task.sleep(for: .seconds(60), clock: clock)
            }
            self?.endTakeFileHeartbeat(id)
        }
    }

    private func takeFileHeartbeatTick() -> Bool {
        takeFileHeartbeatTicks += 1
        touchTakeFilesInUse()
        takeFileQuietTicks = takeFileIsHeld ? 0 : takeFileQuietTicks + 1
        return takeFileQuietTicks < 2
    }

    private func endTakeFileHeartbeat(_ id: UUID) {
        guard takeFileHeartbeatID == id else { return }
        takeFileHeartbeat = nil
    }

    func touchTakeFilesInUse() {
        let now = Date()
        for path in inflightFilesInUse where isInflightFile(URL(fileURLWithPath: path)) {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path)
        }
    }

    /// A take's working file goes once its entry holds the audio, unless something here still reads it.
    func releaseTakeFile(_ file: URL) {
        guard isInflightFile(file), !inflightFileInUse(file) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Copies of takes already in the library go, and so does old scratch; a take that never reached the library comes back as a "(recovered)" entry.
    func sweepInflightRecordings() {
        let dir = inflightRecordingsURL
        let root = library.libraryURL
        let keep = recoveryReferencedFiles.union(
            [pendingRecovery?.sourceURL, pendingRecovery?.audioURL, pendingRecovery?.companionAudioURL]
                .compactMap { $0?.resolvingSymlinksInPath().path }
        )
        let cutoff = takeImportCutoff()
        inflightSweep = Task { [weak self, library] in
            let listed = (try? await OffMain.io(qos: .utility) { AppModel.inflightFiles(in: dir) }) ?? []
            let picked = await self?.pickUpInterruptedDictations(in: listed) ?? []
            let found = listed.filter { !picked.contains($0.url) }
            var recovered = 0
            var deleted = 0
            let modified = Dictionary(found.map { ($0.url, $0.modified) }, uniquingKeysWith: { first, _ in first })
            for file in AppModel.staleInflightFiles(in: found, keeping: keep, now: Date(), takesSince: cutoff) {
                if self?.inflightFileInUse(file) == true { continue }
                let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let isTake = AppModel.isImportableTake(file, modified: modified[file] ?? .distantPast, takesSince: cutoff)
                let paired = isTake ? AppModel.pairedMeetingMic(for: file, in: found) : nil
                let mic = paired.flatMap { keep.contains($0.resolvingSymlinksInPath().path) ? nil : $0 }
                let micBytes = (try? mic?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard isTake, bytes > AppModel.emptyTakeBytes || micBytes > AppModel.emptyTakeBytes else {
                    if (try? FileManager.default.removeItem(at: file)) != nil { deleted += 1 }
                    continue
                }
                // A take cut off by a crash may still carry the sizes its writer opened with.
                _ = try? await OffMain.io(qos: .utility) { WAVHeaderRepair.makeReadable(file) }
                let digest = await SourceDigest.digest(of: file)
                if let digest, await library.hasEntry(digest: digest) {
                    // A crash after the take reached its entry, before its mic was settled: the copy stays until a record names the mic.
                    if let mic, await self?.giveMicToSavedTake(mic, take: file, digest: digest) != true { continue }
                    if (try? FileManager.default.removeItem(at: file)) != nil { deleted += 1 }
                    continue
                }
                let startedAt = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                var mixed: URL?
                var waitingMic: StoppedMicTrack?
                if let mic, await !AppModel.isStereoFile(file) {
                    let note = MicTrackNote.read(for: mic)
                    let start = StoppedMicTrack(file: mic, offset: note?.offset ?? 0, stoppedEarly: note?.stoppedEarly ?? false)
                    var tried = false
                    if await self?.hasRoomToFold(mac: file, mic: mic, mono: false) == true {
                        tried = true
                        mixed = try? await AppModel.mixMeetingFiles(
                            mac: file, mic: mic, micOffset: start.offset, micStoppedEarly: start.stoppedEarly, in: dir, mono: nil
                        )
                    }
                    if mixed == nil {
                        waitingMic = start
                        if tried { waitingMic?.failedMixes = 1 }
                    }
                }
                do {
                    // Copied, not moved: the original goes only once the entry holds the audio.
                    let category: EntryCategory = paired != nil || AppModel.inflightTakeSource(file) == .systemAudio ? .meeting : .transcription
                    let entry = try await library.add(
                        transcript: AppModel.untranscribedTranscript(of: mixed ?? file, language: nil),
                        audioSource: mixed ?? file,
                        category: category,
                        title: AppModel.recoveredRecordingTitle(startedAt: startedAt, category: category),
                        // The Mac file's own digest, even for a mix: a copy of it left behind is then known as saved.
                        sourceDigest: digest,
                        source: AppModel.inflightTakeSource(file)
                    )
                    recovered += 1
                    var micKept = true
                    if let waitingMic { micKept = await self?.keepMicTrack(waitingMic, forEntry: entry.id) ?? false }
                    // Until the mic's record is on disk, the take's copy stays to pair with it, so the next launch can try again.
                    if micKept, self?.inflightFileInUse(file) != true { try? FileManager.default.removeItem(at: file) }
                    if let mic, waitingMic == nil, self?.inflightFileInUse(mic) != true {
                        try? FileManager.default.removeItem(at: mic)
                        try? FileManager.default.removeItem(at: MicTrackNote.url(for: mic))
                    }
                } catch {
                    ParolaLog.error(.appRecovery, "an orphaned take could not be brought back", [.error: .error(error)])
                }
                if let mixed { try? FileManager.default.removeItem(at: mixed) }
            }
            _ = try? await OffMain.io(qos: .utility) { AppModel.removeOrphanedMicNotes(in: dir) }
            await self?.awaitTrimSettling()
            let staging = (try? await OffMain.io(qos: .utility) { AppModel.staleStagingFolders(in: root, now: Date()) }) ?? []
            for folder in staging where await AppModel.salvageStagingFolder(folder, into: library) {
                recovered += 1
            }
            if deleted > 0 {
                ParolaLog.notice(.appRecovery, "stale in-flight takes deleted", [.count: .int(deleted)])
            }
            if recovered > 0 {
                ParolaLog.notice(.appRecovery, "orphaned takes brought back", [.count: .int(recovered)])
                self?.refreshLibrary()
            }
        }
    }

    /// The `.parola.tmp` folders a save left in the library when it was cut off, once ten minutes quiet, contents included.
    nonisolated static func staleStagingFolders(in root: URL, now: Date) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let listed = (try? FileManager.default.contentsOfDirectory(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: keys)) ?? []
        return listed.filter { url in
            guard url.lastPathComponent.hasSuffix(".parola.tmp"),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isDirectory == true else { return false }
            return newestModification(in: url, besides: values.contentModificationDate) < now.addingTimeInterval(-10 * 60)
        }
    }

    /// A copy into the folder moves its file's date, not the folder's, so the newest of them says when the folder was last written.
    private nonisolated static func newestModification(in folder: URL, besides folderDate: Date?) -> Date {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let dates = contents.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return (dates + [folderDate ?? .distantPast]).max() ?? .distantPast
    }

    /// Whatever a cut-off save's folder holds becomes an entry, the whole document if it was complete; the folder goes only once the entry exists.
    nonisolated static func salvageStagingFolder(_ folder: URL, into library: LibraryStore) async -> Bool {
        let fm = FileManager.default
        let staged = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first(where: { $0.lastPathComponent.hasPrefix("audio.") })
        if let staged, let digest = await SourceDigest.digest(of: staged), await library.hasEntry(digest: digest) {
            try? fm.removeItem(at: folder)
            return false
        }
        let entry: LibraryEntry?
        if let document = try? ParolaDocument.read(at: folder) {
            entry = try? await library.add(
                transcript: document.transcript,
                audioSource: document.audioURL,
                category: document.manifest.category,
                title: document.manifest.title,
                titleSource: document.manifest.titleSource,
                source: document.manifest.source
            )
        } else if let audio = staged {
            let startedAt = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            entry = try? await library.add(
                transcript: untranscribedTranscript(of: audio, language: nil),
                audioSource: audio,
                title: recoveredRecordingTitle(startedAt: startedAt)
            )
        } else {
            try? fm.removeItem(at: folder)
            return false
        }
        guard entry != nil else {
            ParolaLog.error(.appRecovery, "a save cut off mid-write could not be brought back")
            return false
        }
        try? fm.removeItem(at: folder)
        return true
    }

    /// A meeting's mix in progress, made again by the next fold: one left by a crash is cleared as soon as it is quiet.
    nonisolated static func isMeetingScratch(_ file: URL) -> Bool {
        file.pathExtension.lowercased() == "wav" && file.lastPathComponent.hasPrefix(RecordingScratch.meetingMixPrefix + "-")
    }

    /// A note beside a mic file that is gone says nothing any more.
    nonisolated static func removeOrphanedMicNotes(in folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(RecordingScratch.meetingMicPrefix + "-") && name.hasSuffix(".json") {
            let note = folder.appendingPathComponent(name)
            let mic = note.deletingPathExtension().appendingPathExtension("wav")
            if !FileManager.default.fileExists(atPath: mic.path) { try? FileManager.default.removeItem(at: note) }
        }
    }

    /// The meeting microphone track named for `take`, among the files a sweep found beside it.
    nonisolated static func pairedMeetingMic(for take: URL, in files: [(url: URL, modified: Date)]) -> URL? {
        let name = take.lastPathComponent
        return files.first { RecordingScratch.takeNames(pairedWith: $0.url).contains(name) }?.url
    }

    nonisolated static let emptyTakeBytes = RecordingScratch.emptyTakeBytes

    /// The regular .wav files in the folder; anything else there is left alone.
    nonisolated static func inflightFiles(in dir: URL) -> [(url: URL, modified: Date)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { url in
            guard url.pathExtension.lowercased() == "wav",
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (url: url, modified: values.contentModificationDate ?? .distantPast)
        }
    }

    /// When this build first swept the library; an earlier build's dictation left parola-mic files too, so older ones stay scratch.
    func takeImportCutoff() -> Date {
        let marker = recoveryDirectoryURL.appendingPathComponent("take-import-cutoff")
        let format = ISO8601DateFormatter()
        if let text = try? String(contentsOf: marker, encoding: .utf8),
           let date = format.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            // Set while the clock ran ahead, it would turn every microphone take until that day into scratch.
            return date > Date() ? .distantPast : date
        }
        let now = Date()
        try? FileManager.default.createDirectory(at: recoveryDirectoryURL, withIntermediateDirectories: true)
        try? format.string(from: now).write(to: marker, atomically: true, encoding: .utf8)
        return now
    }

    /// A take the sweep may bring back: any take prefix, but a parola-mic file only if it was written after the cutoff.
    nonisolated static func isImportableTake(_ file: URL, modified: Date, takesSince cutoff: Date) -> Bool {
        guard RecordingScratch.isTake(file) else { return false }
        return !file.lastPathComponent.hasPrefix("parola-mic-") || modified >= cutoff
    }

    nonisolated static func inflightTakeSource(_ file: URL) -> EntrySource {
        file.lastPathComponent.hasPrefix("parola-system") ? .systemAudio : .microphone
    }

    /// Files not kept for an offer and quiet long enough: a take or a mix in progress after ten minutes, other scratch after two days, a mic track never beside its take.
    nonisolated static func staleInflightFiles(
        in files: [(url: URL, modified: Date)],
        keeping: Set<String>,
        now: Date,
        takesSince cutoff: Date = .distantPast
    ) -> [URL] {
        let names = Set(files.map(\.url.lastPathComponent))
        return files
            .filter { file in
                guard !keeping.contains(file.url.resolvingSymlinksInPath().path) else { return false }
                guard !RecordingScratch.takeNames(pairedWith: file.url).contains(where: names.contains) else { return false }
                let isTake = isImportableTake(file.url, modified: file.modified, takesSince: cutoff)
                let quiet: TimeInterval = isTake || isMeetingScratch(file.url) ? 10 * 60 : 48 * 3600
                // A take dated ahead was recorded while the clock was wrong; waiting for that day would hide it until then.
                return file.modified < now.addingTimeInterval(-quiet) || (isTake && file.modified > now.addingTimeInterval(quiet))
            }
            .map(\.url)
    }
}
