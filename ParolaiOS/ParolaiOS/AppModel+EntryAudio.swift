import Foundation
import ParolaCore

extension AppModel {
    nonisolated static func audioDeletedNote(on date: Date, bundle: Bundle = .main) -> String {
        String(localized: "This transcript's audio was deleted on \(AppFormat.day(date)), so it can't be played or transcribed again.", bundle: bundle)
    }

    nonisolated static func hasStoredAudio(_ entry: LibraryEntry) -> Bool {
        entry.manifest.audioFilename?.isEmpty == false
    }

    /// A take saved as audio alone, or a run that heard nothing; a bundle stamped before word counts goes by its model.
    nonisolated static func hasNoWords(_ entry: LibraryEntry) -> Bool {
        entry.wordCount.map { $0 == 0 } ?? entry.modelName.isEmpty
    }

    /// Why Delete Audio can't run on this entry now, or nil when it can. Playing is no reason: the delete stops it first.
    func audioDeletionBlocker(for entry: LibraryEntry) -> String? {
        if let deleted = entry.audioDeletedAt ?? audioDeletions[entry.id] { return Self.audioDeletedNote(on: deleted) }
        guard Self.hasStoredAudio(entry) else { return String(localized: "This transcript came in without its audio.") }
        if Self.hasNoWords(entry) {
            return String(localized: "This recording has no transcribed words yet, so its audio is all it holds.")
        }
        if coordinator.transcribingEntryID == entry.id {
            return String(localized: "Parola is still working on this recording. Try again when it finishes.")
        }
        return nil
    }

    func canDeleteAudio(of entry: LibraryEntry) -> Bool {
        audioDeletionBlocker(for: entry) == nil
    }

    /// Deletes the entry's media for good and keeps its transcript; the caller stops any playback of it first.
    @discardableResult
    func deleteAudio(of id: LibraryEntry.ID) async -> LibraryEntry? {
        do {
            let entry = try await library.deleteAudio(of: id)
            audioDeletions[id] = entry.audioDeletedAt ?? Date()
            refreshLibrary()
            return entry
        } catch {
            ParolaLog.error(.library, "the audio was not deleted", [.error: .error(error)])
            lastError = Self.audioDeletionFailure(error)
            refreshLibrary()
            return nil
        }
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

enum AudioDeletionCopy {
    static func title(for entry: LibraryEntry?) -> String {
        guard let entry else { return "" }
        return String(localized: "Delete the audio of “\(LibraryEntryDisplay.listTitle(for: entry, showsAITitle: true))”?")
    }

    static var message: String { String(localized: "The audio file is deleted from your library, with its video if it has one, and can't be brought back. The transcript stays, but it can't be played or transcribed again.") }
}
