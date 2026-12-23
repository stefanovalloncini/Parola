import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("The Queue's Save to folder", .timeLimit(.minutes(1)))
struct QueueSaveToTests {
    private func makeModel(_ label: String) async throws -> (AppModel, first: UUID, second: UUID) {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        let first = try await model.folderStore.create(named: "Clients")
        let second = try await model.folderStore.create(named: "Archive")
        await model.reloadFolders()
        return (model, first.id, second.id)
    }

    private func audio(_ name: String) throws -> URL {
        let directory = makeTempLibraryURL("queue-audio")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func transcript() -> Transcript {
        Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hello")], language: "en", modelName: "stub")
    }

    private func landed(_ job: BatchJob, in model: AppModel) async throws -> LibraryEntry {
        let current = try #require(model.batchJobs.first { $0.id == job.id })
        return try await model.land(.batchJob(current, transcript: transcript())).value
    }

    @Test("A waiting row moved to another folder lands there")
    func waitingRowLandsInNewFolder() async throws {
        let (model, first, second) = try await makeModel("queue-waiting")
        let job = BatchJob(url: try audio("queue-waiting.wav"), folderID: first)
        model.batchJobs = [job]

        model.setBatchJobsFolder([job.id], to: second)

        #expect(try await landed(job, in: model).folderID == second)
    }

    @Test("A running row moved to another folder lands there")
    func runningRowLandsInNewFolder() async throws {
        let (model, _, second) = try await makeModel("queue-running")
        let job = BatchJob(url: try audio("queue-running.wav"), status: .transcribing)
        model.batchJobs = [job]

        model.setBatchJobsFolder([job.id], to: second)

        #expect(try await landed(job, in: model).folderID == second)
    }

    @Test("A row whose folder is deleted goes to the Library at once and lands there")
    func deletedFolderSendsRowToLibrary() async throws {
        let (model, first, _) = try await makeModel("queue-deleted")
        let job = BatchJob(url: try audio("queue-deleted.wav"), folderID: first)
        model.batchJobs = [job]
        model.settings.queueSaveToFolder = first

        model.deleteFolder(first)

        #expect(model.batchJobs.first?.folderID == nil)
        #expect(model.settings.queueSaveToFolder == nil)
        await model.settleFolderWork()
        #expect(try await landed(job, in: model).folderID == nil)
    }

    @Test("A waiting file and link come back in their folder after a quit, and a queue saved without folders still reads")
    func folderSurvivesRelaunch() async throws {
        let (model, first, second) = try await makeModel("queue-relaunch")
        let library = model.library.libraryURL
        let file = try audio("queue-relaunch.wav")
        let link = try #require(URL(string: "https://example.com/queued"))
        let inLine = "https://example.com/in-line"
        let job = BatchJob(url: file, folderID: first)
        model.batchJobs = [job, BatchJob(url: link, folderID: first)]
        model.setBatchJobsFolder([job.id], to: second)
        model.noteIntake(link: inLine, folder: first)
        model.deferredLinks = [.transcribe(inLine)]

        let restored = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)

        #expect(restored.batchJobs.map(\.url) == [file, link])
        #expect(restored.batchJobs.map(\.folderID) == [second, first])
        #expect(restored.takeIntakeFolder(inLine) == first)
        restored.cancelCurrentWork()

        try JSONEncoder().encode([["url": file]]).write(to: restored.batchQueueFileURL)
        let older = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: library)
        #expect(older.batchJobs.map(\.url) == [file])
    }

    @Test("The header default reaches items added after it changes, not those already queued")
    func headerDefaultAppliesToLaterItems() async throws {
        let (model, first, second) = try await makeModel("queue-default")
        let directory = makeTempLibraryURL("queue-default-files")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let one = directory.appendingPathComponent("one.wav")
        let two = directory.appendingPathComponent("two.wav")
        for url in [one, two] { try Data("x".utf8).write(to: url) }

        model.settings.queueSaveToFolder = first
        model.importBatchFiles([one], showsActivity: false)
        await model.awaitBatchImport()
        model.settings.queueSaveToFolder = second
        model.importBatchFiles([two], showsActivity: false)
        await model.awaitBatchImport()

        let folders = Dictionary(uniqueKeysWithValues: model.batchJobs.map { ($0.displayName, $0.folderID) })
        #expect(folders == ["one": first, "two": second])
        model.cancelAllInFlightBatchJobs()
    }
}
