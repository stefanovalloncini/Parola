import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("transcribe a folder and --recursive", .serialized)
struct TranscribeRecursiveTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cli-recursive-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func touch(_ relative: String, in root: URL) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func tone(_ relative: String, in root: URL) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestAudio.tone(seconds: 0.5, hz: 220, amplitude: 0.3, at: url)
    }

    private func relativePaths(_ files: [Transcribe.BatchFile]) -> [String] {
        files.map { ($0.subfolders + [$0.source.lastPathComponent]).joined(separator: "/") }
    }

    @Test("a folder gives the media files directly in it; --recursive adds its subfolders, skipping hidden files, packages and linked folders, in a stable order")
    func listsTheFolder() throws {
        let root = try makeRoot()
        let outside = try makeRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        for name in ["b.m4a", "a.wav", "notes.txt", ".hidden.wav", "Talk 10.mp3", "Talk 9.mp3",
                     "sub/c.wav", "sub/deeper/d.mov", "sub/.cache/e.wav", ".secret/f.wav",
                     "Old.parola/audio.m4a", "Plugin.bundle/g.wav"] {
            try touch(name, in: root)
        }
        try touch("linked/h.wav", in: outside)
        try touch("loose.wav", in: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: outside.appendingPathComponent("linked"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.wav"), withDestinationURL: outside.appendingPathComponent("loose.wav"))

        let shallow = Transcribe.mediaFiles(in: root, recursive: false)
        let deep = Transcribe.mediaFiles(in: root, recursive: true)

        #expect(relativePaths(shallow) == ["a.wav", "b.m4a", "link.wav", "Talk 9.mp3", "Talk 10.mp3"])
        #expect(relativePaths(deep) == ["a.wav", "b.m4a", "link.wav", "sub/c.wav", "sub/deeper/d.mov", "Talk 9.mp3", "Talk 10.mp3"])
        #expect(relativePaths(Transcribe.mediaFiles(in: root, recursive: true)) == relativePaths(deep))
    }

    @Test("each transcript goes beside its file, or under --output-dir at the same path, and without --recursive the subfolders are left alone", .timeLimit(.minutes(1)))
    func writesBesideOrMirrored() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let talks = root.appendingPathComponent("Talks", isDirectory: true)
        try tone("a.wav", in: talks)
        try tone("2024/b.wav", in: talks)
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 0.5, text: "Words from the folder.")]
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: root.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        func run(_ arguments: [String]) async throws {
            let command = try Transcribe.parse([talks.path, "-m", "openai_whisper-tiny"] + arguments)
            let files = try command.batchFiles()
            try await command.transcribeBatch(files, options: TranscriptionOptions(model: "openai_whisper-tiny"),
                                              queue: BatchQueue(session: session, features: .all))
        }
        let out = root.appendingPathComponent("out", isDirectory: true)
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        try await run(["--output-dir", out.path])
        #expect(exists(out.appendingPathComponent("a.txt")))
        #expect(!exists(out.appendingPathComponent("2024")), "a run without --recursive went into a subfolder")

        try await run(["-r", "--output-dir", out.path])
        let mirrored = out.appendingPathComponent("2024/b.txt")
        #expect(exists(mirrored))
        #expect(try String(contentsOf: mirrored, encoding: .utf8).contains("Words from the folder."))

        try await run(["--recursive"])
        #expect(exists(talks.appendingPathComponent("a.txt")))
        #expect(exists(talks.appendingPathComponent("2024/b.txt")))
    }

    @Test("a folder refuses -o and --tracks, and an empty folder says where to look")
    func refusals() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try touch("sub/c.wav", in: root)

        let withOutput = try Transcribe.parse([root.path, "-o", root.appendingPathComponent("x.txt").path])
        #expect(throws: (any Error).self) { try withOutput.batchFiles() }
        let empty = try Transcribe.parse([root.path])
        #expect(throws: (any Error).self) { try empty.batchFiles() }
        #expect(try Transcribe.parse([root.path, "-r"]).batchFiles().count == 1)
        #expect(throws: (any Error).self) { try Transcribe.parse(["a.wav", "b.wav", "--tracks", "-r"]) }
    }
}
