import Foundation
import ParolaCore

/// A Delete Audio waiting on its alert.
struct AudioDeletionAsk: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let title: String
}

extension AppModel {

    /// The words every control that needs the audio gives once it was deleted, and the transcript's band.
    nonisolated static func audioDeletedNote(on date: Date, bundle: Bundle = .main) -> String {
        String(localized: "This transcript's audio was deleted on \(AppFormat.day(date)), so it can't be played or transcribed again.", bundle: bundle)
    }

    var selectedEntryAudioDeletedAt: Date? {
        selectedEntryID.flatMap { libraryEntry(id: $0) }?.audioDeletedAt
    }

    /// A take saved as audio alone, or a run that heard nothing; a bundle stamped before word counts goes by its model.
    nonisolated static func hasNoWords(_ entry: LibraryEntry) -> Bool {
        entry.wordCount.map { $0 == 0 } ?? entry.modelName.isEmpty
    }

    /// A take that left no audio and no words, kept for what was written about it.
    nonisolated static func holdsOnlyNotes(_ entry: LibraryEntry) -> Bool {
        !hasStoredAudio(entry) && hasNoWords(entry) && !entry.takeNotes.isEmpty
    }

    /// Something is still reading or writing this entry's audio: a run, a take's full pass or mic track, or the steps after a landing.
    func entryAudioIsBusy(_ id: LibraryEntry.ID, holdingSwap: Bool = false) -> Bool {
        if retranscribeRequest?.entryID == id || deferredReruns.contains(where: { $0.entryID == id }) { return true }
        if micTrackRecords[id] != nil || micTracksArriving[id] != nil || entriesFinishingLanding[id] != nil { return true }
        if selectedEntryID == id, relabelState == .running { return true }
        if entryTrims.isTrimming(id) || (!holdingSwap && entryTrims.isSwapping(id)) { return true }
        switch livePassStates[id] {
        case .waiting, .running, .checkingSignOffs, .checkingLanguages: return true
        case .failed, nil: break
        }
        let queued = batchJobs.filter { $0.status == .pending || $0.status == .transcribing }
        return queued.contains { batchReruns[$0.id]?.entryID == id }
    }

    func beginLandingSteps(of id: LibraryEntry.ID) {
        entriesFinishingLanding[id, default: 0] += 1
    }

    func endLandingSteps(of id: LibraryEntry.ID) {
        let left = (entriesFinishingLanding[id] ?? 1) - 1
        entriesFinishingLanding[id] = left > 0 ? left : nil
    }

    func entryAudioIsPlaying(_ id: LibraryEntry.ID) -> Bool {
        (selectedEntryID == id && playback.isPlaying) || entryWindows.existingSession(for: id)?.playback.isPlaying == true
    }

    func entryIsOpen(_ id: LibraryEntry.ID) -> Bool {
        selectedEntryID == id || entryWindows.existingSession(for: id) != nil
    }

    /// Why Delete Audio can't run on this entry now, or nil when it can. Playing is no reason: the delete stops it first.
    func audioDeletionBlocker(for id: LibraryEntry.ID) -> String? {
        guard let entry = libraryEntry(id: id) else { return String(localized: "That transcript isn't in the library.") }
        if let deleted = entry.audioDeletedAt { return Self.audioDeletedNote(on: deleted) }
        guard Self.hasStoredAudio(entry) else { return String(localized: "This transcript came in without its audio.") }
        if Self.hasNoWords(entry) {
            return String(localized: "This recording has no transcribed words yet, so its audio is all it holds.")
        }
        if entryAudioIsBusy(id) {
            return String(localized: "Parola is still working on this recording. Try again when it finishes.")
        }
        return nil
    }

    func canDeleteAudio(of id: LibraryEntry.ID) -> Bool {
        audioDeletionBlocker(for: id) == nil
    }

    var canDeleteSelectedEntryAudio: Bool {
        guard let id = selectedEntryID else { return false }
        return canDeleteAudio(of: id)
    }

    func askToDeleteAudio(of id: LibraryEntry.ID) {
        guard let entry = libraryEntry(id: id) else { return }
        if let reason = audioDeletionBlocker(for: id) {
            warn(reason, title: .audioNotDeleted)
            return
        }
        pendingAudioDeletion = AudioDeletionAsk(
            entryID: id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        )
    }

    func confirmDeleteAudio() {
        guard let ask = pendingAudioDeletion else { return }
        pendingAudioDeletion = nil
        Task { await deleteAudio(of: ask.entryID) }
    }

    /// Deletes one entry's audio and raises the warning banner with the reason when it stays.
    @discardableResult
    func deleteAudio(of id: LibraryEntry.ID) async -> Bool {
        guard let reason = await removeAudio(of: id) else { return true }
        warn(reason, title: .audioNotDeleted)
        return false
    }

    /// The one way an entry loses its audio: an unsaved edit is saved first, and its playback stops before the file goes. Nil once it is gone, else why it stayed.
    /// Without `flushing`, nothing suspends before the store's delete, for a caller that has just made sure no edit waits.
    /// Audio that goes by age gives the manifest it was `judged` by, for the store to check against the disk, and leaves Recently Deleted alone.
    func removeAudio(of id: LibraryEntry.ID, flushing: Bool = true, judged: ParolaDocument.Manifest? = nil) async -> String? {
        if flushing, selectedEntryID == id, !(await flushPendingTranscriptSave()) {
            return String(localized: "Parola couldn't save your last change, so the audio was kept.")
        }
        if let reason = audioDeletionBlocker(for: id) { return reason }
        if entryAudioIsPlaying(id) {
            if selectedEntryID == id { playback.pauseIfPlaying() }
            entryWindows.existingSession(for: id)?.playback.pauseIfPlaying()
        }
        // Every control that reads the audio greys before the await, so nothing starts on it meanwhile.
        patchLibraryEntry(id: id) { $0.audioFilename = nil }
        let entry: LibraryEntry
        do {
            entry = try await library.deleteAudio(of: id, judged: judged)
        } catch {
            ParolaLog.error(.library, "the audio was not deleted", [.error: .error(error)])
            refreshLibrary()
            return Self.audioDeletionFailure(error)
        }
        landLibraryEntry(entry)
        audioRemoval.forgetAudioRemoval(of: id)
        libraryBundleSizes[id] = 0
        if judged == nil { await library.deleteAudioOfReplacedCopies(of: id) }
        if selectedEntryID == id {
            sourceFileURL = nil
            tearDownPlayer()
        }
        entryWindows.existingSession(for: id)?.reload()
        return nil
    }

    nonisolated static func audioDeletionFailure(_ error: any Error, bundle: Bundle = .main) -> String {
        switch error as? LibraryStore.AudioDeletionRefusal {
        case .inRecentlyDeleted:
            String(localized: "This transcript is in Recently Deleted.", bundle: bundle)
        case .noAudio:
            String(localized: "This transcript came in without its audio.", bundle: bundle)
        case .noWords:
            String(localized: "This recording has no transcribed words yet, so its audio is all it holds.", bundle: bundle)
        case .transcriptUnreadable:
            String(localized: "Parola couldn't read this transcript, so the audio was kept.", bundle: bundle)
        case nil:
            String(localized: "The audio wasn't deleted. \(FailureText.message(for: error))", bundle: bundle)
        }
    }
}
