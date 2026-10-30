import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bulk library actions", .timeLimit(.minutes(1)))
struct BulkLibraryActionsTests {
    let undo = UndoManager()

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        undo.groupsByEvent = false
        model.undoManager = undo
        return model
    }

    private func seed(_ model: AppModel, audio: URL?) async throws -> LibraryEntry {
        try await model.library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "alpha")], language: "en", modelName: "stub"
            ),
            audioSource: audio,
            category: .transcription
        )
    }

    @Test("one undo takes a bulk label off every entry that got it, and leaves the one that had it")
    func bulkLabelUndoesAsOneStep() async throws {
        let model = makeModel("bulklabel")
        let first = try await seed(model, audio: nil)
        let second = try await seed(model, audio: nil)
        let third = try await seed(model, audio: nil)
        await model.refreshLibraryAndWait()
        model.addLabel("keep", to: first.id)
        model.addLabel("work", to: third.id)
        for id in [first.id, third.id] { await model.awaitLabelWrites(for: id) }
        undo.removeAllActions()
        let ids = [first.id, second.id, third.id]

        #expect(model.addLabel("Work", to: ids))
        #expect(model.labels(for: first.id) == ["keep", "Work"])
        #expect(model.labels(for: second.id) == ["Work"])
        #expect(model.labels(for: third.id) == ["work"])

        undo.undo()
        #expect(model.labels(for: first.id) == ["keep"])
        #expect(model.labels(for: second.id) == [])
        #expect(model.labels(for: third.id) == ["work"])
        #expect(!undo.canUndo)

        for id in ids { await model.awaitLabelWrites(for: id) }
        for (id, expected) in [(first.id, ["keep"]), (second.id, []), (third.id, ["work"])] {
            #expect(try await model.library.load(id).entry.labels == expected)
        }
    }

    @Test("Transcribe Again queues one job per entry that has audio, in the order given, and skips the rest")
    func transcribeAgainQueuesEntriesWithAudio() async throws {
        let model = makeModel("bulkrerun")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bulkrerun-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appendingPathComponent("clip.wav")
        try Data("RIFFfakeaudio".utf8).write(to: clip)
        let first = try await seed(model, audio: clip)
        let silent = try await seed(model, audio: nil)
        let third = try await seed(model, audio: clip)
        await model.refreshLibraryAndWait()
        let running = BatchJob(url: URL(fileURLWithPath: "/tmp/bulkrerun-running.wav"), status: .transcribing)
        model.batchJobs = [running]

        model.askToTranscribeEntriesAgain([first.id, silent.id, third.id])
        let ask = try #require(model.pendingBulkRetranscribe)
        #expect(ask.entryIDs == [first.id, third.id])
        #expect(ask.skipped == 1)

        model.confirmTranscribeEntriesAgain()

        #expect(model.pendingBulkRetranscribe == nil)
        let queued = Array(model.batchJobs.dropFirst())
        let urls = [first, third].map { entry in
            model.libraryEntry(id: entry.id).map { $0.bundleURL.appendingPathComponent($0.manifest.audioFilename ?? "") }
        }
        #expect(queued.map(\.url) == urls.compactMap { $0 })
        #expect(queued.map { model.batchReruns[$0.id]?.entryID } == [first.id, third.id])
        #expect(queued.allSatisfy { $0.status == .pending })
    }
}
