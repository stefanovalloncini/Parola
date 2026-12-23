import ArgumentParser
import Foundation
import Testing
import ParolaCore
@testable import parola

@Suite("parola library search, show and export, and parola ask")
struct LibraryEntriesTests {
    private struct CannedModel: LanguageModel {
        func respond(history: [ChatTurn]) async throws -> String { "In March [1]." }
    }

    @Test("reads a kept entry from another process's library, and nothing of one in Recently Deleted")
    func readsKeptEntriesOnly() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cli-entries-\(UUID().uuidString)/Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library.deletingLastPathComponent()) }
        let app = LibraryStore(libraryURL: library, extraIndexer: nil)
        let folder = try await LibraryFolderStore(libraryURL: library).create(named: "Clients")
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Welcome."),
                TranscriptSegment(id: 1, start: 65, end: 70, text: "The launch moved to March.", speaker: "Anna"),
            ],
            language: "en", modelName: "m", durationSeconds: 70
        )
        let kept = try await app.add(transcript: transcript, audioSource: nil, title: "Planning", folderID: folder.id)
        let nested = try await LibraryFolderStore(libraryURL: library).create(named: "Clients", in: folder.id)
        let below = try await app.add(transcript: transcript, audioSource: nil, title: "Below", folderID: nested.id)
        let deleted = try await app.add(transcript: transcript, audioSource: nil, title: "Old planning")
        try await app.delete(deleted.id)
        await app.flush()

        let reader = await LibraryReader(store: LibraryStore(libraryURL: library, extraIndexer: nil, role: .reader))
        let found = try await Library.Search.parse(["launch", "--folder", "clients"]).matches(in: reader)
        #expect(Set(found.map(\.id)) == [kept.id, below.id])
        #expect(found.first { $0.id == kept.id }?.lines.map(\.seconds) == [65])
        let onlyBelow = try await Library.Search.parse(["launch", "--folder", "Clients/Clients"]).matches(in: reader)
        #expect(onlyBelow.map(\.id) == [below.id])

        let exported = try await Library.Export.parse([kept.id, "--format", "srt"]).rendered(from: reader)
        #expect(String(decoding: exported, as: UTF8.self).contains("00:01:05,000 --> 00:01:10,000"))
        for id in [deleted.id, "nope", "../Library/\(kept.id)"] {
            await #expect(throws: ExitCode.self) { try await reader.entry(id) }
        }

        #expect(throws: ExitCode.self) { try existingLibraryStore(at: library.path + "-gone") }

        let answer = try await Ask.parse(["When is the launch?", "--folder", "Clients/Clients"]).answer(from: reader) { _ in CannedModel() }
        #expect(answer.hasPrefix("In March [1]."))
        #expect(answer.contains("[1] `\(below.id)` Below"))
    }
}
