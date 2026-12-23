import Foundation
import ParolaCore

/// The library a command reads, with the folders and the people its words can name. Nothing here writes, so it works with the app open or closed.
struct LibraryReader: Sendable {
    let store: LibraryStore
    let folders: LibraryFolderTree
    let people: [Person]

    init(store: LibraryStore) async {
        self.store = store
        folders = await LibraryFolderStore(libraryURL: store.libraryURL, role: .reader).tree
        people = PeopleStore.readPeople(at: store.libraryURL.deletingLastPathComponent().appending(path: PeopleStore.defaultStorageURL.lastPathComponent))
    }

    func folder(at path: String) throws -> LibraryFolder {
        do {
            return try folders.resolve(path: path)
        } catch {
            throw usageError(error.localizedDescription)
        }
    }

    /// An entry of the library; one in Recently Deleted is not there.
    func entry(_ id: String) async throws -> LoadedEntry {
        guard let loaded = try? await store.load(id), loaded.entry.deletedAt == nil else {
            throw usageError("No transcript in the library has the id \(id). `parola library search` prints the ids.")
        }
        return loaded
    }
}
