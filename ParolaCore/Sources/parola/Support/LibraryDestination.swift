import Foundation
import ParolaCore

/// Where `--save-to-library` files a run: the library, and the folder resolved before anything is decoded.
struct LibraryDestination: Sendable {
    let store: LibraryStore
    let folderID: UUID?
    /// The app's setting asks for the save, not the command, so a file the library already holds isn't saved again.
    var savesOnlyNew = false

    /// A folder path that names no folder is said before any work starts, with the folders there are.
    static func resolve(in store: LibraryStore, folder: String?) async throws -> LibraryDestination {
        guard let folder else { return LibraryDestination(store: store, folderID: nil) }
        let tree = await LibraryFolderStore(libraryURL: store.libraryURL, role: .reader).tree
        do {
            return LibraryDestination(store: store, folderID: try tree.resolve(path: folder).id)
        } catch {
            throw usageError(error.localizedDescription)
        }
    }

    /// The new entry, which keeps a copy of `audio`, or takes the file itself with `consumesAudio`.
    func save(
        _ transcript: Transcript, audio: URL?, digest: String?, title: String?, source: EntrySource,
        consumesAudio: Bool = false, conversationSpeakers: [String]? = nil
    ) async throws -> LibraryEntry {
        try await store.add(
            transcript: transcript, audioSource: audio, title: title, sourceDigest: digest, source: source,
            consumesAudio: consumesAudio, folderID: folderID, conversationSpeakers: conversationSpeakers
        )
    }

    /// The `--mcp` result's line for a save, in the MCP server's words; a failed save is reported there, not thrown.
    static func note(for save: () async throws -> LibraryEntry) async -> String {
        do {
            return "Saved to the library as `\(try await save().id)`."
        } catch {
            return "Saving to the library failed: \(error.localizedDescription)"
        }
    }
}
