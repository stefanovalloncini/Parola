import AppKit
import Foundation
import ParolaCore
import UniformTypeIdentifiers

extension AppModel {
    nonisolated static func hasStoredAudio(_ entry: LibraryEntry) -> Bool {
        entry.manifest.audioFilename?.isEmpty == false
    }

    var selectedEntryHasStoredAudio: Bool {
        guard let id = selectedEntryID, let entry = libraryEntry(id: id) else { return false }
        return Self.hasStoredAudio(entry)
    }

    nonisolated static func storedAudioURL(of entry: LibraryEntry) throws -> URL {
        guard let name = entry.manifest.audioFilename, !name.isEmpty else {
            throw ParolaError.ioError(
                entry.audioDeletedAt.map { audioDeletedNote(on: $0) } ?? String(localized: "This transcript came in without its audio.")
            )
        }
        let url = entry.bundleURL.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParolaError.ioError(String(localized: "The file was moved or deleted."))
        }
        return url
    }

    /// A byte copy of the entry's own file. The entry's file is never the one removed to make room.
    nonisolated static func copyStoredAudio(of entry: LibraryEntry, to destination: URL) throws {
        let source = try storedAudioURL(of: entry)
        guard source.resolvingSymlinksInPath().path != destination.resolvingSymlinksInPath().path else {
            throw ParolaError.ioError(String(localized: "That file is the transcript's own audio. Choose another name or folder."))
        }
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.copyItem(at: source, to: destination)
    }

    func exportAudio(of id: LibraryEntry.ID, to url: URL) async throws {
        guard let entry = libraryEntry(id: id) else { throw ParolaError.ioError(String(localized: "That transcript isn't in the library.")) }
        try await OffMain.io {
            try Self.copyStoredAudio(of: entry, to: url)
            OutputMarker.mark(url)
        }
    }

    func exportAudio(of id: LibraryEntry.ID) {
        guard let entry = libraryEntry(id: id), Self.hasStoredAudio(entry) else { return }
        let fileExtension = ((entry.manifest.audioFilename ?? "") as NSString).pathExtension
        let name = TranscriptShareFile.safeName(for: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles))
        let types = UTType(filenameExtension: fileExtension).map { [$0] } ?? []
        Task { [weak self] in
            guard let self, let url = await filePicker.chooseSaveDestination(
                suggestedName: fileExtension.isEmpty ? name : "\(name).\(fileExtension)", allowedTypes: types,
                message: PersonalDataHider(self).notHiddenNote
            ) else { return }
            do {
                try await exportAudio(of: id, to: url)
            } catch {
                ParolaLog.error(.export, "audio export failed", [.error: .error(error)])
                exportNotice = .failed(error)
            }
        }
    }
}
