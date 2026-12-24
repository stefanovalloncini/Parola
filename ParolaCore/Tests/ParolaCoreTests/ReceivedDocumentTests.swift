import Foundation
import Testing
@testable import ParolaCore

@Suite("Documents from somebody else", .tags(.fileSystem))
struct ReceivedDocumentTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-received-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func document(audio: URL? = nil) throws -> URL {
        try ParolaDocument.write(
            transcript: Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")], language: "en", modelName: "tiny"),
            audioURL: audio, to: folder.appendingPathComponent("received.parola")
        )
    }

    private func change(_ file: String, of document: URL, _ change: (inout [String: Any]) -> Void) throws {
        let url = document.appendingPathComponent(file)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func ownFile() throws -> URL {
        let own = folder.appendingPathComponent("own.m4a")
        try Data("mine".utf8).write(to: own)
        return own
    }

    @Test("a document's audio is a file of its own", arguments: ["../own.m4a", "x/../../own.m4a", ".."])
    func audioStaysInside(name: String) throws {
        _ = try ownFile()
        let document = try document()
        try change("manifest.json", of: document) { $0["audioFilename"] = name }
        #expect(try ParolaDocument.read(at: document).audioURL == nil)
    }

    @Test("a document that links to other files brings none of them into the library")
    func linksStayOut() async throws {
        let own = try ownFile()
        let document = try document()
        try FileManager.default.createSymbolicLink(at: document.appendingPathComponent("audio.m4a"), withDestinationURL: own)
        let store = LibraryStore(storeAt: folder.appendingPathComponent("library"), extraIndexer: nil, seams: LibraryStore.TestSeams())
        let entry = try await store.adopt(parolaBundle: document)
        #expect(try await store.load(entry.id).document.audioURL == nil)
        #expect(try Data(contentsOf: own) == Data("mine".utf8))
    }

    @Test("a document with impossible lengths and counts opens, and the library still adds up")
    func impossibleNumbers() async throws {
        let document = try document()
        try change("manifest.json", of: document) {
            $0["durationSeconds"] = 1e300
            $0["transcriptionSeconds"] = 1e300
            $0["wordCount"] = Int.max
        }
        let store = LibraryStore(storeAt: folder.appendingPathComponent("library"), extraIndexer: nil, seams: LibraryStore.TestSeams())
        _ = try await store.adopt(parolaBundle: document)
        _ = try await store.adopt(parolaBundle: document)
        let entries = await store.list()
        #expect(entries.count == 2)
        let now = Date()
        _ = WidgetSnapshot.week(of: entries, now: now, calendar: .current)
        _ = DesktopWidgetSnapshot.today(of: entries, showsDictation: true, now: now, calendar: .current)
        _ = LibraryStatistics.compute(entries: entries, now: now, calendar: .current)
        if #available(macOS 26.0, *) { _ = entries.map { TranscriptEntity(entry: $0).displayRepresentation } }
    }
}
