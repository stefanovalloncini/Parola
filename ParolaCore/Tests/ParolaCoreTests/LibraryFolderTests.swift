import Testing
import Foundation
@testable import ParolaCore

@Suite("Library folders", .tags(.fileSystem))
struct LibraryFolderTests {
    private func makeLibraryURL() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-folder-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeTranscript() -> Transcript {
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 0.5, text: "hi")], language: "en", modelName: "tiny")
    }

    private func foldersFile(in library: URL) -> URL {
        library.appendingPathComponent(".folders/folders.json")
    }

    private func writeFoldersFile(_ json: String, in library: URL) throws {
        let directory = library.appendingPathComponent(".folders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: foldersFile(in: library))
    }

    @Test("a manifest with no folder encodes without the key, and a folder ID survives write, updateManifest and add")
    func manifestRoundTrip() async throws {
        let library = try makeLibraryURL()
        let store = LibraryStore(storeAt: library, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let plain = try await store.add(transcript: makeTranscript(), audioSource: nil)
        let plainManifest = try String(contentsOf: plain.bundleURL.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(!plainManifest.contains("folderID"))
        try ParolaDocument.updateManifest(at: plain.bundleURL) { $0.title = "Renamed" }
        #expect(!(try String(contentsOf: plain.bundleURL.appendingPathComponent("manifest.json"), encoding: .utf8)).contains("folderID"))
        #expect(plain.manifest.version == ParolaDocument.Manifest.currentVersion)

        let folder = UUID()
        let target = library.appendingPathComponent("written.parola")
        try ParolaDocument.write(transcript: makeTranscript(), audioURL: nil, to: target, folderID: folder)
        #expect(try ParolaDocument.read(at: target).manifest.folderID == folder)
        try ParolaDocument.updateManifest(at: target) { $0.title = "Edited" }
        #expect(try ParolaDocument.read(at: target).manifest.folderID == folder)

        let added = try await store.add(transcript: makeTranscript(), audioSource: nil, folderID: folder)
        #expect(added.folderID == folder)
        #expect(try ParolaDocument.read(at: added.bundleURL).manifest.folderID == folder)

        let other = LibraryStore(storeAt: try makeLibraryURL(), extraIndexer: nil, seams: LibraryStore.TestSeams())
        let foreign = try await other.adopt(parolaBundle: added.bundleURL)
        #expect(foreign.folderID == nil)
        let mine = UUID()
        let filed = try await other.adopt(parolaBundle: added.bundleURL, folderID: mine)
        #expect(filed.folderID == mine)
    }

    @Test("two stores on one library keep both edits, and the stale one picks up the other's change")
    func twoProcessesLoseNothing() async throws {
        let library = try makeLibraryURL()
        let first = LibraryFolderStore(libraryURL: library)
        let acme = try await first.create(named: "Acme")
        let courses = try await first.create(named: "Courses")
        let second = LibraryFolderStore(libraryURL: library)
        #expect(await second.tree.folders.count == 2)
        #expect(await first.reloadIfChangedElsewhere() == false)

        let entries = LibraryStore(storeAt: library, extraIndexer: nil, seams: LibraryStore.TestSeams())
        let entry = try await entries.add(transcript: makeTranscript(), audioSource: nil)
        try await entries.setFolder(acme.id, for: [entry.id])

        let notes = try await first.create(named: "Notes")
        try await second.move(courses.id, to: acme.id)

        let reader = LibraryFolderStore(libraryURL: library, role: .reader)
        let onDisk = await reader.tree
        #expect(onDisk.contains(notes.id))
        #expect(onDisk.folder(id: courses.id)?.parentID == acme.id)

        #expect(await first.reloadIfChangedElsewhere() == true)
        #expect(await first.tree.folder(id: courses.id)?.parentID == acme.id)
        #expect(await first.tree.contains(notes.id))
        #expect(await entries.list().first?.folderID == acme.id)
    }

    @Test("a bad tree never hangs or gets lost")
    func badTrees() async throws {
        let library = try makeLibraryURL()
        let store = LibraryFolderStore(libraryURL: library)
        let clients = try await store.create(named: "Clients")
        let acme = try await store.create(named: "Acme", in: clients.id)
        await #expect(throws: LibraryFolderStore.StoreError.wouldNestIntoItself) { try await store.move(clients.id, to: clients.id) }
        await #expect(throws: LibraryFolderStore.StoreError.wouldNestIntoItself) { try await store.move(clients.id, to: acme.id) }
        await #expect(throws: LibraryFolderStore.StoreError.nameTaken("acme")) { try await store.create(named: "acme", in: clients.id) }

        let removed = try await store.delete(clients.id)
        #expect(removed.count == 2)
        _ = try await store.create(named: "Clients")
        let restored = try await store.restore(removed)
        #expect(restored.map(\.id).contains(acme.id))
        #expect(restored.first { $0.id == clients.id }?.name == "Clients 2")
        #expect(await store.tree.folder(id: acme.id)?.parentID == clients.id)

        let looped = try makeLibraryURL()
        let a = UUID(), b = UUID(), orphan = UUID()
        try writeFoldersFile("""
        {"version": 1, "folders": [
          {"id": "\(a)", "name": "A", "parentID": "\(b)", "createdAt": "2026-01-01T00:00:00Z"},
          {"id": "\(b)", "name": "B", "parentID": "\(a)", "createdAt": "2026-01-01T00:00:00Z"},
          {"id": "\(orphan)", "name": "Orphan", "parentID": "\(UUID())", "createdAt": "2026-01-01T00:00:00Z"}
        ]}
        """, in: looped)
        let tree = await LibraryFolderStore(libraryURL: looped).tree
        #expect(tree.folders.count == 3)
        #expect(tree.subtree(of: a).union(tree.subtree(of: b)) == [a, b])
        #expect(tree.children(of: nil).contains { $0.id == orphan })
        #expect(tree.children(of: nil).count == 2)
        #expect(tree.path(of: a) != nil && tree.path(of: b) != nil)

        let broken = try makeLibraryURL()
        try writeFoldersFile("{ not json", in: broken)
        let owner = LibraryFolderStore(libraryURL: broken)
        #expect(await owner.tree.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: foldersFile(in: broken).path))
        let names = try FileManager.default.contentsOfDirectory(atPath: broken.appendingPathComponent(".folders").path)
        let aside = try #require(names.first { $0.hasPrefix("folders-unreadable-") })
        #expect(try String(contentsOf: broken.appendingPathComponent(".folders/\(aside)"), encoding: .utf8) == "{ not json")
        _ = try await owner.create(named: "Fresh")
        #expect(try String(contentsOf: broken.appendingPathComponent(".folders/\(aside)"), encoding: .utf8) == "{ not json")

        let newer = try makeLibraryURL()
        let newerJSON = #"{"version": 2, "folders": [{"id": "\#(UUID())", "name": "Future", "createdAt": "2026-01-01T00:00:00Z"}]}"#
        try writeFoldersFile(newerJSON, in: newer)
        let guarded = LibraryFolderStore(libraryURL: newer)
        #expect(await guarded.isReadOnly)
        #expect(await guarded.tree.folders.count == 1)
        await #expect(throws: LibraryFolderStore.StoreError.newerVersion) { try await guarded.create(named: "Mine") }
        #expect(try String(contentsOf: foldersFile(in: newer), encoding: .utf8) == newerJSON)

        let readerLibrary = try makeLibraryURL()
        let reader = LibraryFolderStore(libraryURL: readerLibrary, role: .reader)
        await #expect(throws: LibraryFolderStore.StoreError.readOnly) { try await reader.create(named: "Nope") }
        #expect(!FileManager.default.fileExists(atPath: readerLibrary.appendingPathComponent(".folders").path))
    }

    @Test("colour, symbol and pin survive a write and a reload, an old file without them loads, and the previous shape reads the new file")
    func appearanceRoundTrip() async throws {
        let old = try makeLibraryURL()
        let id = UUID()
        let oldJSON = #"{"version": 1, "folders": [{"id": "\#(id)", "name": "Clients", "createdAt": "2026-01-01T00:00:00Z"}]}"#
        try writeFoldersFile(oldJSON, in: old)
        let store = LibraryFolderStore(libraryURL: old)
        let loaded = try #require(await store.tree.folder(id: id))
        #expect(loaded.color == nil && loaded.symbol == nil && loaded.pinnedAt == nil)
        try await store.rename(id, to: "Customers")
        let rewritten = try JSONSerialization.jsonObject(with: Data(contentsOf: foldersFile(in: old))) as? [String: Any]
        let keys = Set(try #require((rewritten?["folders"] as? [[String: Any]])?.first).keys)
        #expect(keys == ["id", "name", "createdAt"])
        try await store.rename(id, to: "Clients")

        try await store.restyle(id, color: "teal", symbol: "briefcase")
        let pinDate = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.setPinned(id, true, at: pinDate)
        try await store.setPinned(id, true, at: pinDate.addingTimeInterval(60))
        struct PreviousFolder: Decodable {
            var id: UUID
            var name: String
            var parentID: UUID?
            var createdAt: Date
        }
        struct PreviousContents: Decodable {
            var version: Int
            var folders: [PreviousFolder]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let previous = try decoder.decode(PreviousContents.self, from: Data(contentsOf: foldersFile(in: old)))
        #expect(previous.version == 1)
        #expect(previous.folders.map(\.id) == [id])
        #expect(previous.folders.first?.name == "Clients")

        let reread = try #require(await LibraryFolderStore(libraryURL: old, role: .reader).tree.folder(id: id))
        #expect(reread.color == "teal")
        #expect(reread.symbol == "briefcase")
        #expect(reread.pinnedAt == pinDate)

        try await store.restyle(id, color: nil, symbol: nil)
        try await store.setPinned(id, false)
        let cleared = try String(contentsOf: foldersFile(in: old), encoding: .utf8)
        #expect(!cleared.contains("color") && !cleared.contains("symbol") && !cleared.contains("pinnedAt"))
    }

    private func entry(_ id: String, in folder: UUID?, created: TimeInterval, opened: TimeInterval? = nil, seconds: Double = 60) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSince1970: created), originalAudioName: "\(id).m4a", modelName: "tiny", language: "en"
        )
        manifest.durationSeconds = seconds
        manifest.folderID = folder
        manifest.lastOpenedAt = opened.map(Date.init(timeIntervalSince1970:))
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/\(id).parola"), manifest: manifest)
    }

    @Test("summaries add subfolders into their parents, and the shelf puts pins first, the latest pin leading, then the top level by last use")
    func shelfOrder() {
        let base = Date(timeIntervalSince1970: 1_000)
        let clients = LibraryFolder(name: "Clients", createdAt: base)
        let acme = LibraryFolder(name: "Acme", parentID: clients.id, createdAt: base, pinnedAt: base.addingTimeInterval(10))
        let notes = LibraryFolder(name: "Notes", createdAt: base)
        let fresh = LibraryFolder(name: "Fresh", createdAt: base.addingTimeInterval(500))
        let archive = LibraryFolder(name: "Archive", createdAt: base, pinnedAt: base.addingTimeInterval(20))
        let tree = LibraryFolderTree(folders: [clients, acme, notes, fresh, archive])
        let entries = [
            entry("a", in: acme.id, created: 2_000, seconds: 30),
            entry("b", in: clients.id, created: 1_100, opened: 3_000, seconds: 90),
            entry("c", in: notes.id, created: 2_500),
            entry("d", in: nil, created: 9_000),
        ]
        let summaries = tree.summaries(for: entries)
        #expect(summaries[clients.id] == LibraryFolderSummary(
            count: 2, seconds: 120, lastChange: Date(timeIntervalSince1970: 2_000), lastUsed: Date(timeIntervalSince1970: 3_000)
        ))
        #expect(summaries[acme.id]?.count == 1)
        #expect(summaries[fresh.id] == nil)
        #expect(tree.counts(for: entries) == summaries.mapValues(\.count))

        #expect(tree.shelf(summaries: summaries).map(\.name) == ["Archive", "Acme", "Clients", "Notes", "Fresh"])
    }
}
