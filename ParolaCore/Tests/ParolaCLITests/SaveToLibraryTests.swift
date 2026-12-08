import ArgumentParser
import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("parola transcribe --save-to-library", .serialized)
struct SaveToLibraryTests {
    private static func session(in folder: URL) async -> TranscriptionSession {
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 1, text: "Saved from the command line.")]
        ))
        return TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
    }

    @Test("the run lands in the library, filed in --folder; the same file again gets a second entry, unless --skip-duplicates")
    func savesWithTheDuplicateRules() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cli-save-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Library", isDirectory: true)
        let store = LibraryStore(libraryURL: libraryURL, extraIndexer: nil)
        let lectures = try await LibraryFolderStore(libraryURL: libraryURL).create(named: "Lectures")
        let clip = try TestAudio.tone(seconds: 1, hz: 220, amplitude: 0.3, at: root.appendingPathComponent("talk.wav"))
        let session = await Self.session(in: root)
        let options = TranscriptionOptions(model: "openai_whisper-tiny")

        for extra in [[], [], ["--skip-duplicates"]] {
            let command = try Transcribe.parse(
                [clip.path, "-m", "openai_whisper-tiny", "--save-to-library", "--folder", "Lectures", "-o", root.appendingPathComponent("talk.txt").path] + extra
            )
            let destination = try await LibraryDestination.resolve(in: store, folder: command.folder)
            try await command.transcribeSingle(input: .file(clip), options: options, session: session, store: store, saving: destination)
        }

        let entries = await store.list()
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.folderID == lectures.id })
        #expect(Set(entries.compactMap(\.sourceDigest)).count == 1)
        let loaded = try await store.load(try #require(entries.first?.id))
        #expect(loaded.document.transcript.segments.map(\.text) == ["Saved from the command line."])
    }

    @Test("--folder needs --save-to-library, and a folder the library doesn't have is refused before anything runs")
    func folderChecks() async throws {
        #expect(throws: (any Error).self) { try Transcribe.parse(["talk.wav", "--folder", "Lectures"]) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-save-folder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(libraryURL: root, extraIndexer: nil)
        await #expect(throws: ExitCode.self) { _ = try await LibraryDestination.resolve(in: store, folder: "Nowhere") }
    }
}
