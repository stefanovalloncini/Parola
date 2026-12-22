import Foundation
import ParolaCore

/// Names the undo step a swap registers as it runs, so a swap that fails can take that step back alone.
private final class SwapUndoToken: Sendable {}

/// A Restore Original waiting on its alert.
struct OriginalRestoreAsk: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let title: String
}

extension AppModel {
    nonisolated static func trimActionName(bundle: Bundle = .main) -> String {
        String(localized: "Trim Audio", bundle: bundle)
    }

    nonisolated static func restoreOriginalActionName(bundle: Bundle = .main) -> String {
        String(localized: "Restore Original", bundle: bundle)
    }

    nonisolated static func trimBusyNote(bundle: Bundle = .main) -> String {
        String(localized: "Parola is still working on this recording. Try again when it finishes.", bundle: bundle)
    }

    // MARK: - Whether it can run

    /// Why Trim Audio can't run on this entry now, or nil when it can. Playing is no reason: the trim stops it first.
    func trimBlocker(for id: LibraryEntry.ID, holdingSwap: Bool = false) -> String? {
        guard let entry = libraryEntry(id: id) else {
            return deletedEntries.contains { $0.id == id }
                ? String(localized: "This transcript is in Recently Deleted.")
                : String(localized: "That transcript isn't in the library.")
        }
        if let deleted = entry.audioDeletedAt { return Self.audioDeletedNote(on: deleted) }
        guard Self.hasStoredAudio(entry) else { return String(localized: "This transcript came in without its audio.") }
        return swapBlocker(for: id, holdingSwap: holdingSwap)
    }

    /// Why the entry's content can't be swapped now; `holdingSwap` leaves out the caller's own hold on it.
    private func swapBlocker(for id: LibraryEntry.ID, holdingSwap: Bool = false) -> String? {
        if entryAudioIsBusy(id, holdingSwap: holdingSwap) { return Self.trimBusyNote() }
        if aiIsRunning(for: id) { return String(localized: "Wait for Parola to finish with this transcript, then trim.") }
        return nil
    }

    func canTrimAudio(of id: LibraryEntry.ID) -> Bool {
        trimBlocker(for: id) == nil
    }

    /// A trim or a restore of the open entry is under way, so nothing else may start on its audio or transcript.
    var selectedEntryIsSwapping: Bool {
        selectedEntryID.map(entryTrims.isBusy) ?? false
    }

    var canTrimSelectedEntryAudio: Bool {
        guard let id = selectedEntryID else { return false }
        return canTrimAudio(of: id)
    }

    /// A result landing after the swap would carry no stale mark, so an AI run for the entry holds it off.
    private func aiIsRunning(for id: LibraryEntry.ID) -> Bool {
        [AIJobRegistry.Kind.summary, .chapters, .actionItems, .prompt].contains { aiJobs.isRunning($0, for: id) }
            || aiJobs.chatReplies.turn(for: id)?.isReplying == true
    }

    nonisolated static func trimFailure(_ error: any Error, bundle: Bundle = .main) -> String {
        switch error as? TrimRefusal {
        case .noAudio:
            String(localized: "This transcript came in without its audio.", bundle: bundle)
        case .notAFile:
            String(localized: "This recording's audio isn't a plain file, so it can't be trimmed.", bundle: bundle)
        case .severalTracks:
            String(localized: "Parola trims recordings with one audio track, and this one has more.", bundle: bundle)
        case .videoCodec:
            String(localized: "Parola trims video in H.264 or HEVC, and this recording's video is in another format.", bundle: bundle)
        case .videoContainer:
            String(localized: "Parola trims videos in .mov, .mp4 and .m4v files, and this recording is in another kind of file.", bundle: bundle)
        case .protectedMedia:
            String(localized: "This recording is protected against copying, so it can't be trimmed.", bundle: bundle)
        case .severalVideoTracks:
            String(localized: "This recording has more than one picture track, so it can't be trimmed.", bundle: bundle)
        case .transparency:
            String(localized: "This recording's picture has transparency, so it can't be trimmed.", bundle: bundle)
        case .textTracks:
            String(localized: "This recording has subtitles or chapters stored in the file, so it can't be trimmed.", bundle: bundle)
        case .otherTracks:
            String(localized: "This recording has other tracks besides its picture and sound, so it can't be trimmed.", bundle: bundle)
        case .soundAndPictureApart:
            String(localized: "The sound and the picture in this recording don't run together from start to end, so it can't be trimmed.", bundle: bundle)
        case .volumeCannotClone:
            String(localized: "The disk the library is on can't make quick copies, so videos on it can't be trimmed.", bundle: bundle)
        case .unreadablePicture:
            String(localized: "Part of this recording's picture couldn't be read, so it was left as it was.", bundle: bundle)
        case .handPickedTrack:
            String(localized: "This transcript was made from an audio track picked by hand, so it can't be trimmed.", bundle: bundle)
        case .skippedAudio:
            String(localized: "Parts of this recording couldn't be read, so it can't be trimmed.", bundle: bundle)
        case .unreadable:
            String(localized: "Parola can't read this recording's audio to the end, so it can't be trimmed.", bundle: bundle)
        case .tooManyChannels:
            String(localized: "Parola trims compressed audio with one or two channels, and this recording has more.", bundle: bundle)
        case .readsShort:
            String(localized: "The audio file isn't as long as this transcript says, so it can't be trimmed.", bundle: bundle)
        case .wrongLength:
            String(localized: "The trimmed audio came out the wrong length, so the recording was left as it was.", bundle: bundle)
        case .nothingToRemove:
            String(localized: "Nothing would be cut, or less than a second would be left.", bundle: bundle)
        case .inRecentlyDeleted:
            String(localized: "This transcript is in Recently Deleted.", bundle: bundle)
        case .audioChanged:
            String(localized: "The recording changed while it was being trimmed, so it was left as it was.", bundle: bundle)
        case .notEnoughRoom:
            String(localized: "There isn't enough free space on this Mac to trim this recording.", bundle: bundle)
        case .volumeCannotSwap:
            String(localized: "The disk the library is on can't swap folders in one step, so its recordings can't be trimmed.", bundle: bundle)
        case .originalGone:
            String(localized: "The original recording is no longer in Recently Deleted.", bundle: bundle)
        case nil:
            error is CancellationError
                ? String(localized: "The trim was canceled. The recording is as it was.", bundle: bundle)
                : String(localized: "The recording wasn't trimmed. \(FailureText.message(for: error))", bundle: bundle)
        }
    }

    // MARK: - Trimming

    /// Cuts `ranges` (seconds of the recording as it is) after saving any edit; the entry is locked until it lands or stops.
    @discardableResult
    func trimAudio(of id: LibraryEntry.ID, removing ranges: [Range<Double>]) async throws -> LibraryStore.TrimOutcome {
        await awaitTrimSettling()
        if let reason = trimBlocker(for: id) { throw TrimNotDone(reason: reason) }
        entryTrims.swapping[id] = loadedContent(of: id) ?? ContentStamp(nil)
        defer {
            entryTrims.running[id] = nil
            entryTrims.swapping[id] = nil
        }
        if selectedEntryID == id, !(await flushPendingTranscriptSave()) {
            throw TrimNotDone(reason: String(localized: "Parola couldn't save your last change, so the recording wasn't trimmed."))
        }
        if let reason = trimBlocker(for: id, holdingSwap: true) { throw TrimNotDone(reason: reason) }
        let position = selectedEntryID == id ? currentTimeSeconds : nil
        stopShowing(id)
        let stop = AudioTrim.Stop()
        entryTrims.running[id] = EntryTrims.Running(stop: stop, progress: 0)
        let outcome: LibraryStore.TrimOutcome
        do {
            outcome = try await library.trim(
                id, removing: ranges, stop: stop,
                hasRoom: { [weak self] bytes in await self?.libraryHasRoom(for: bytes) ?? true },
                progress: { [weak self, gate = TrimProgressGate()] fraction in
                    guard gate.passes(fraction) else { return }
                    Task { @MainActor in self?.noteTrimProgress(fraction, of: id) }
                }
            )
        } catch {
            ParolaLog.error(.library, "a recording was not trimmed", [.error: .error(error)])
            refreshLibrary()
            throw TrimNotDone(reason: Self.trimFailure(error))
        }
        audioRemoval.keepAudio(of: id)
        await adoptSwappedContent(outcome.entry, transcript: outcome.transcript, position: position.map(outcome.plan.time(of:)))
        if selectedEntryID == id { registerSwapUndo(of: id, to: .beforeTrim, actionName: Self.trimActionName()) }
        return outcome
    }

    /// The trim writes into the library, so its room is asked of the library's disk, not the recordings' scratch.
    func libraryHasRoom(for bytes: Int64) async -> Bool {
        let probe = entryTrims.freeSpace
        let url = library.libraryURL
        guard let free = await Self.freeDiskSpace({ probe(url) }) else { return true }
        return free - bytes >= Self.meetingFoldMarginBytes
    }

    nonisolated static func freeSpace(at url: URL) -> Int64? {
        let values = try? existingAncestor(of: url).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func noteTrimProgress(_ fraction: Double, of id: LibraryEntry.ID) {
        guard entryTrims.running[id] != nil else { return }
        entryTrims.running[id]?.progress = min(1, fraction)
    }

    /// Stops a trim that hasn't reached its swap; the entry stays as it was.
    func cancelTrim(of id: LibraryEntry.ID) {
        entryTrims.running[id]?.stop.stop()
    }

    /// Playback and Read Aloud of the entry stop before its content changes under them.
    private func stopShowing(_ id: LibraryEntry.ID) {
        if entryAudioIsPlaying(id) {
            if selectedEntryID == id { playback.pauseIfPlaying() }
            entryWindows.existingSession(for: id)?.playback.pauseIfPlaying()
        }
        readAloud.entryRemoved(id)
    }

    /// The row and the open transcript take the new content in one step, then the player (at `position`) and entry window.
    private func adoptSwappedContent(_ entry: LibraryEntry, transcript: Transcript?, position: Double?) async {
        let id = entry.id
        var installed = transcript
        if installed == nil, selectedEntryID == id {
            installed = try? await library.load(id).document.transcript
        }
        landLibraryEntry(entry)
        libraryBundleSizes[id] = nil
        entryTrims.swaps &+= 1
        if selectedEntryID == id {
            if let installed {
                installStoredTranscript(installed, keepingUndo: true)
            } else {
                clearLoadedEntry()
            }
        }
        entryTrims.swapping[id] = nil
        if selectedEntryID == id {
            let audio = try? Self.storedAudioURL(of: entry)
            sourceFileURL = audio
            if let audio {
                installPlayer(for: audio)
                adoptLoadedMediaDuration()
                if let position { seekPlayer(to: position) }
            } else {
                tearDownPlayer()
            }
        }
        entryWindows.existingSession(for: id)?.reload()
        await refreshLibraryAndWait()
    }

    // MARK: - Undo, redo and Restore Original

    /// A step that swaps the entry back to its copy of `kind`, found when it runs so a redo finds the copy its undo made.
    /// The undo manager doesn't keep a step's target alive, so the step itself holds `target` until it runs or goes.
    private func registerSwapUndo(
        of entryID: LibraryEntry.ID, to kind: ReplacedContent.Kind, actionName: String, target: SwapUndoToken? = nil
    ) {
        registerUndoStep(actionName: actionName, target: target) { model in
            withExtendedLifetime(target) { model.undoSwap(entryID, to: kind, actionName: actionName) }
        }
    }

    /// Runs as Undo or Redo and holds the entry at once; a refused Undo goes back on top, a refused Redo is dropped.
    private func undoSwap(_ entryID: LibraryEntry.ID, to kind: ReplacedContent.Kind, actionName: String) {
        let redoing = undoManager?.isRedoing == true
        if let reason = swapBlocker(for: entryID) {
            warn(reason, title: .undoFailed)
            if !redoing { Task { self.registerSwapUndo(of: entryID, to: kind, actionName: actionName) } }
            return
        }
        let token = SwapUndoToken()
        registerSwapUndo(of: entryID, to: kind.opposite, actionName: actionName, target: token)
        entryTrims.swapping[entryID] = loadedContent(of: entryID) ?? ContentStamp(nil)
        Task { await swapBack(entryID, to: kind, actionName: actionName, token: token, redoing: redoing) }
    }

    /// A gone copy clears every step under it; any other failure drops the step it registered, and an Undo goes back on top.
    private func swapBack(
        _ entryID: LibraryEntry.ID, to kind: ReplacedContent.Kind, actionName: String, token: SwapUndoToken, redoing: Bool
    ) async {
        do {
            try await restoreCopy(of: entryID, kind: kind, held: true)
        } catch {
            if (error as? TrimRefusal) == .originalGone {
                undoManager?.removeAllActions()
            } else {
                undoManager?.removeAllActions(withTarget: token)
                if !redoing { registerSwapUndo(of: entryID, to: kind, actionName: actionName) }
            }
            warn((error as? TrimNotDone)?.reason ?? Self.trimFailure(error), title: .undoFailed)
        }
    }

    /// The Recently Deleted copy that holds the entry as it was before it was trimmed, while it is there.
    func originalCopy(of id: LibraryEntry.ID) -> LibraryEntry? {
        guard let originalID = libraryEntry(id: id)?.trimmed?.originalEntryID else { return nil }
        return deletedEntries.first {
            $0.id == originalID && $0.replacedBy?.entryID == id && $0.replacedBy?.kind == .beforeTrim
        }
    }

    /// The copy a swap back to `kind` restores: for the original, the one the entry's trim names; for the trimmed version, the newest.
    private func replacedCopy(of entryID: LibraryEntry.ID, kind: ReplacedContent.Kind) async -> LibraryEntry? {
        let copies = await library.replacedCopies(of: entryID).filter { $0.replacedBy?.kind == kind && $0.replacedBy?.committed == true }
        guard kind == .beforeTrim else { return copies.first }
        guard let originalID = libraryEntry(id: entryID)?.trimmed?.originalEntryID else { return nil }
        return copies.first { $0.id == originalID }
    }

    /// `held`: an undo step already holds the entry, so no other step lands on it before this runs.
    private func restoreCopy(of entryID: LibraryEntry.ID, kind: ReplacedContent.Kind, held: Bool = false) async throws {
        if !held {
            if let reason = swapBlocker(for: entryID) { throw TrimNotDone(reason: reason) }
            entryTrims.swapping[entryID] = loadedContent(of: entryID) ?? ContentStamp(nil)
        }
        defer { entryTrims.swapping[entryID] = nil }
        await awaitTrimSettling()
        if selectedEntryID == entryID, !(await flushPendingTranscriptSave()) {
            throw TrimNotDone(reason: String(localized: "Parola couldn't save your last change, so the recording wasn't changed."))
        }
        guard let copy = await replacedCopy(of: entryID, kind: kind) else { throw TrimRefusal.originalGone }
        if let reason = swapBlocker(for: entryID, holdingSwap: true) { throw TrimNotDone(reason: reason) }
        stopShowing(entryID)
        let outcome = try await library.restoreReplacedContent(of: entryID, from: copy.id)
        audioRemoval.keepAudio(of: entryID)
        await adoptSwappedContent(outcome.entry, transcript: nil, position: nil)
    }

    func askToRestoreOriginal(of id: LibraryEntry.ID) {
        guard let entry = libraryEntry(id: id), originalCopy(of: id) != nil else { return }
        entryTrims.restoreAsk = OriginalRestoreAsk(
            entryID: id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        )
    }

    func confirmRestoreOriginal() {
        guard let ask = entryTrims.restoreAsk else { return }
        entryTrims.restoreAsk = nil
        Task { await restoreOriginal(of: ask.entryID) }
    }

    /// Puts the recording back as it was before the trim; the trimmed version moves to Recently Deleted. Undo trims it again.
    @discardableResult
    func restoreOriginal(of id: LibraryEntry.ID) async -> Bool {
        do {
            try await restoreCopy(of: id, kind: .beforeTrim)
        } catch {
            warn((error as? TrimNotDone)?.reason ?? Self.trimFailure(error), title: .originalNotRestored)
            return false
        }
        if selectedEntryID == id { registerSwapUndo(of: id, to: .afterTrim, actionName: Self.restoreOriginalActionName()) }
        return true
    }

    /// The content a save of the open transcript must still find: while a trim or a restore runs, the content it started from.
    func loadedContent(of id: LibraryEntry.ID) -> ContentStamp? {
        entryTrims.swapping[id] ?? libraryEntry(id: id).map { ContentStamp($0.manifest.contentID) }
    }

    // MARK: - Across a quit

    /// A trim or a restore a quit or a crash cut short is settled before anything else reads the library at launch.
    func settleInterruptedTrims() {
        entryTrims.settling = Task { [weak self, library] in
            if await library.finishInterruptedReplacements() { self?.refreshLibrary() }
        }
    }

    func awaitTrimSettling() async {
        await entryTrims.settling?.value
    }
}
