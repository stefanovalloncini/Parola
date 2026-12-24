import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Incoming URL handling")
@MainActor
struct URLHandlingTests {
    private func makeModel() throws -> (AppModel, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-url-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let model = AppModel(libraryURL: tmp, defaults: temporaryDefaults())
        return (model, tmp)
    }

    private var sampleAudioURL: URL {
        Bundle(for: BundleAnchor.self).url(forResource: "sample", withExtension: "wav")!
    }

    @Test("a .parola URL is adopted into the library")
    func adoptParola() async throws {
        let (model, _) = try makeModel()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratch-\(UUID().uuidString).parola", isDirectory: true)
        try ParolaDocument.write(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "x")],
                language: "en",
                modelName: "tiny"
            ),
            audioURL: sampleAudioURL,
            to: scratch
        )

        await model.handleIncoming(url: scratch)

        let entries = await model.library.list()
        #expect(entries.count == 1)
        #expect(FileManager.default.fileExists(atPath: scratch.path), "a file opened in place is the person's own")
    }

    @Test("only what iOS left in the app's Inbox is removed after it was taken in")
    func deliveredFilesGo() throws {
        let documents = FileManager.default.temporaryDirectory.appending(path: "parola-delivered-\(UUID().uuidString)", directoryHint: .isDirectory)
        let inbox = documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox.appending(path: "Folder"), withIntermediateDirectories: true)
        let delivered = inbox.appending(path: "Memo.m4a")
        let kept = [documents.appending(path: "Memo.m4a"), inbox.appending(path: "Folder/Memo.m4a")]
        for file in kept + [delivered] {
            try Data("x".utf8).write(to: file)
            AppModel.removeDelivered(file, inbox: inbox)
        }
        #expect(!FileManager.default.fileExists(atPath: delivered.path))
        #expect(kept.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }
}

private final class BundleAnchor {}
