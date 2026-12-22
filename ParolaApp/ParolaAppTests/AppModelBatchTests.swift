import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

// @unchecked: only written from the observation callback, which the model raises on the main actor.
private final class BatchObservationFlag: @unchecked Sendable {
    var fired = false
}

@MainActor
@Suite("AppModel batch")
struct AppModelBatchTests {

    private static func makeURL(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/AppModelBatchTests/\(name).wav")
    }

    /// A parked file has to still be on disk when the drain comes for it.
    private static func makeFile(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppModelBatchTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data("RIFF".utf8))
        return url
    }

    private static func makeJob(_ name: String, status: BatchJob.Status = .pending) -> BatchJob {
        BatchJob(url: makeURL(name), status: status)
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        temporaryDefaults()
    }

    private func makeModel() -> AppModel {
        AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: makeTempLibraryURL("batch"))
    }

    private static func makeTranscript() -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")],
            language: "en",
            modelName: "stub"
        )
    }

    @Test("toggling a batch preset appends it and ignores duplicates")
    func toggleBatchPresetsDeduplicates() {
        let model = makeModel()
        model.batchExportPresetIDs = []
        let srt = ExportPreset.builtIn(for: .srt)!.id
        let txt = ExportPreset.builtIn(for: .txt)!.id

        model.toggleBatchExportPreset(srt)
        model.toggleBatchExportPreset(txt)

        #expect(model.batchExportPresetIDs == [srt, txt])

        model.toggleBatchExportPreset(txt)
        #expect(model.batchExportPresetIDs == [srt])
    }

    @Test("reorderPendingBatchJobs moves only pending jobs and preserves their ids")
    func reorderPreservesIDs() {
        let model = makeModel()
        let a = Self.makeJob("a")
        let b = Self.makeJob("b")
        let c = Self.makeJob("c")
        model.batchJobs = [a, b, c]

        model.reorderPendingBatchJobs(from: IndexSet(integer: 0), to: 3)

        #expect(model.batchJobs.map(\.id) == [b.id, c.id, a.id])
    }

    @Test("reorderPendingBatchJobs keeps non-pending jobs in place")
    func reorderSkipsNonPending() {
        let model = makeModel()
        let done = Self.makeJob("done", status: .done)
        let p1 = Self.makeJob("p1")
        let p2 = Self.makeJob("p2")
        let failed = Self.makeJob("fail", status: .failed)
        model.batchJobs = [done, p1, p2, failed]

        model.reorderPendingBatchJobs(from: IndexSet(integer: 1), to: 0)

        #expect(model.batchJobs[0].id == done.id)
        #expect(model.batchJobs[3].id == failed.id)
        #expect(model.batchJobs[1].id == p2.id)
        #expect(model.batchJobs[2].id == p1.id)
    }

    @Test("moveBatchJobToTop reorders within pending slice and is a no-op for non-pending")
    func moveJobToTop() {
        let model = makeModel()
        let p1 = Self.makeJob("p1")
        let p2 = Self.makeJob("p2")
        let p3 = Self.makeJob("p3")
        model.batchJobs = [p1, p2, p3]

        model.moveBatchJobToTop(p3.id)

        #expect(model.batchJobs.map(\.id) == [p3.id, p1.id, p2.id])

        let frozen = Self.makeJob("done", status: .done)
        model.batchJobs = [frozen, p1, p2]
        model.moveBatchJobToTop(frozen.id)
        #expect(model.batchJobs.map(\.id) == [frozen.id, p1.id, p2.id])
    }

    @Test("Move to Top sends the waiting rows first in their own order, and loses and repeats none")
    func moveToTopKeepsEveryJob() {
        let model = makeModel()
        let done = Self.makeJob("done", status: .done)
        let running = Self.makeJob("running", status: .transcribing)
        let first = Self.makeJob("first")
        let second = Self.makeJob("second")
        let third = Self.makeJob("third")
        model.batchJobs = [done, running, first, second, third]

        model.moveBatchJobsToTop([third.id, second.id, done.id, running.id])

        #expect(model.batchJobs.map(\.id) == [done.id, running.id, second.id, third.id, first.id])
        #expect(model.batchJobs.map(\.status) == [.done, .transcribing, .pending, .pending, .pending])

        model.moveBatchJobsToTop([second.id])
        #expect(model.batchJobs.map(\.id) == [done.id, running.id, second.id, third.id, first.id])
    }

    @Test("moveBatchJob(before:) places a pending job ahead of the target")
    func moveJobBefore() {
        let model = makeModel()
        let a = Self.makeJob("a")
        let b = Self.makeJob("b")
        let c = Self.makeJob("c")
        model.batchJobs = [a, b, c]

        model.moveBatchJob(c.id, before: a.id)

        #expect(model.batchJobs.map(\.id) == [c.id, a.id, b.id])
    }

    @Test("retryBatchJob resets a failed job to pending and clears its error")
    func retryFailedJob() {
        let model = makeModel()
        let failed = BatchJob(
            url: Self.makeURL("a"),
            status: .failed,
            transcript: Self.makeTranscript(),
            error: "boom"
        )
        model.batchJobs = [failed]
        model.batchProgress.advance(failed.id, to: 0.5)

        model.retryBatchJob(failed.id)

        #expect(model.batchJobs[0].status == .pending)
        #expect(model.batchJobs[0].error == nil)
        #expect(model.batchProgress.fraction(for: failed.id) == 0)
        #expect(model.batchJobs[0].transcript == nil)
        model.batchTask?.cancel()
        model.batchTask = nil
    }

    @Test("retrying a failed job while another is transcribing does not tear down the live batch")
    func retryDuringLiveBatchKeepsQueue() {
        let model = makeModel()
        let running = Self.makeJob("running", status: .transcribing)
        let failed = Self.makeJob("a", status: .failed)
        model.batchJobs = [running, failed]

        model.retryBatchJob(failed.id)

        #expect(model.batchJobs[0].status == .transcribing)  // live job untouched
        #expect(model.batchJobs[1].status == .pending)        // reset; the running batch's resume picks it up
        #expect(model.batchTask == nil)                       // no new queue spawned -> live batch not cancelled
        model.batchTask?.cancel()
        model.batchTask = nil
    }

    @Test("a run the user cancelled does not ring when it finishes")
    func cancelledRunDoesNotRing() async {
        let model = makeModel()
        model.settings.playSoundWhenFinished = true
        let counter = PlayCounter()
        model.completionSoundPlayer = { counter.bump() }

        await model.handleBatchEvent(.finished)
        #expect(counter.plays == 1)

        model.cancelAllInFlightBatchJobs()
        await model.handleBatchEvent(.finished)
        #expect(counter.plays == 1, "a cancelled run must stay silent even when the drain starts another wave")
    }

    @Test("cancelBatchJob removes a non-running job from the list")
    func cancelRemovesFinishedJob() {
        let model = makeModel()
        let done = Self.makeJob("done", status: .done)
        let pending = Self.makeJob("p")
        model.batchJobs = [done, pending]
        model.selectedBatchJobID = done.id

        model.cancelBatchJob(done.id)

        #expect(model.batchJobs.map(\.id) == [pending.id])
        #expect(model.selectedBatchJobID == pending.id)
    }

    /// The Batch page's ✕ is per file: the row next to it must still be waiting when the click lands.
    @Test("cancelling one queued job leaves the rest of the queue alone")
    func cancelOneJobSparesTheOthers() {
        let model = makeModel()
        let first = Self.makeJob("a")
        let second = Self.makeJob("b")
        let third = Self.makeJob("c")
        model.batchJobs = [first, second, third]

        model.cancelBatchJob(second.id)

        #expect(model.batchJobs.map(\.id) == [first.id, third.id])
        #expect(model.batchJobs.allSatisfy { $0.status == .pending })

        model.cancelAllInFlightBatchJobs()

        #expect(model.batchJobs.allSatisfy { $0.status == .cancelled })
    }

    @Test("clearFinishedBatchJobs keeps pending and running jobs only")
    func clearFinishedKeepsActive() {
        let model = makeModel()
        let done = Self.makeJob("done", status: .done)
        let failed = Self.makeJob("fail", status: .failed)
        let cancelled = Self.makeJob("cancel", status: .cancelled)
        let pending = Self.makeJob("pending")
        let running = Self.makeJob("run", status: .transcribing)
        model.batchJobs = [done, failed, cancelled, pending, running]
        model.selectedBatchJobID = done.id

        model.clearFinishedBatchJobs()

        let ids = model.batchJobs.map(\.id)
        #expect(ids == [pending.id, running.id])
        #expect(model.selectedBatchJobID == pending.id)
    }

    @Test("clearBatch wipes jobs and selection")
    func clearWipesEverything() {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a"), Self.makeJob("b")]
        model.selectedBatchJobID = model.batchJobs[0].id

        model.clearBatch()

        #expect(model.batchJobs.isEmpty)
        #expect(model.selectedBatchJobID == nil)
        #expect(model.batchTask == nil)
    }

    @Test("cancelAllInFlightBatchJobs marks pending and transcribing as cancelled")
    func cancelAllInFlight() {
        let model = makeModel()
        let done = Self.makeJob("done", status: .done)
        let pending = Self.makeJob("pending")
        let running = Self.makeJob("run", status: .transcribing)
        model.batchJobs = [done, pending, running]

        model.cancelAllInFlightBatchJobs()

        #expect(model.batchJobs[0].status == .done)
        #expect(model.batchJobs[1].status == .cancelled)
        #expect(model.batchJobs[2].status == .cancelled)
    }

    @Test("batchIsRunning is true only while a job is transcribing")
    func batchIsRunningFlag() {
        let model = makeModel()
        #expect(model.batchIsRunning == false)

        model.batchJobs = [Self.makeJob("p")]
        #expect(model.batchIsRunning == false)

        model.batchJobs[0].status = .transcribing
        #expect(model.batchIsRunning)
    }

    @Test("the batch preset selection persists through the JSON helpers")
    func batchSelectionRoundTrip() {
        let defaults = makeIsolatedDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("batch"))
        let vtt = ExportPreset.builtIn(for: .vtt)!.id

        model.batchExportPresetIDs = [vtt]

        #expect(model.defaults.readJSON([UUID].self, forKey: "batchExportPresets") == [vtt])
    }

    @Test("batch export specs honor caption length, HTML theme, and per-batch timestamps")
    func batchExportSpecHonorsSharedOptions() {
        let model = makeModel()
        model.settings.subtitleCaptionLengthRaw = CaptionLength.short.rawValue
        model.settings.htmlExportThemeRaw = HtmlExportTheme.sepia.rawValue

        #expect(model.exportSpec(for: .srt, includeTimestamps: false).options.captionLength == .short)
        #expect(model.exportSpec(for: .html, includeTimestamps: true).options.htmlTheme == .sepia)
        #expect(model.exportSpec(for: .html, includeTimestamps: true).options.timestamps)
        #expect(model.exportSpec(for: .md, includeTimestamps: true).options.timestamps)
        #expect(model.exportSpec(for: .txt, includeTimestamps: true).options.timestamps)
    }

    @Test("a completed batch job is post-processed before it is stored and shown")
    func completedBatchJobIsPostProcessed() async {
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.ruleLists.ignoredSegmentRules = [IgnoredSegmentRule(pattern: "uh")]
        model.ruleLists.wordRules = [FindReplaceRule(find: "acme", replace: "Acme")]
        let job = Self.makeJob("clip", status: .transcribing)
        model.batchJobs = [job]

        let raw = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "uh"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "perchè acme spende un po"),
            ],
            language: "it",
            modelName: "stub"
        )
        await model.handleBatchEvent(.completed(jobID: job.id, transcript: raw))
        model.openBatchJobTranscript(job.id)

        #expect(model.transcript?.segments.map(\.text) == ["perché Acme spende un po'"])
        #expect(model.batchJobs[0].transcript?.segments.map(\.text) == ["perché Acme spende un po'"])
        #expect(model.batchJobs[0].status == .done)
    }

    private static func makeScratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppModelBatchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func waitForFile(at url: URL, timeout: TimeInterval = 30) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: url.path) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    @Test("a completed batch job runs the auto-export rules for its source")
    func completedBatchJobRunsAutoExportRules() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let model = makeModel()
        model.batchExportPresetIDs = []
        model.autoExportRules = [AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id])]
        let source = scratch.appendingPathComponent("clip.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let written = await Self.waitForFile(at: scratch.appendingPathComponent("clip.txt"))
        #expect(written)
    }

    @Test("a batch preset keeps the plain name; a rule's preset of the same format adds its own")
    func batchSidecarWinsOverAutoExportRule() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let model = makeModel()
        var timestampedSpec = ExportSpec.standard(for: .md)
        timestampedSpec.options.timestamps = true
        let timestampedMarkdown = model.addExportPreset(name: "Markdown with timestamps", spec: timestampedSpec)
        model.batchExportPresetIDs = [timestampedMarkdown.id]
        model.settings.markdownTimestamps = false
        model.autoExportRules = [
            AutoExportRule(
                sourceExtensions: ["wav"],
                presetIDs: [ExportPreset.builtIn(for: .md)!.id, ExportPreset.builtIn(for: .txt)!.id]
            )
        ]
        let source = scratch.appendingPathComponent("clip.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let mdURL = scratch.appendingPathComponent("clip.md")
        let ruleMdURL = scratch.appendingPathComponent("clip.Transcript-md.md")
        let mdWritten = await Self.waitForFile(at: mdURL)
        let ruleMdWritten = await Self.waitForFile(at: ruleMdURL)
        let txtWritten = await Self.waitForFile(at: scratch.appendingPathComponent("clip.txt"))
        #expect(mdWritten)
        #expect(ruleMdWritten)
        #expect(txtWritten)
        let markdown = try String(contentsOf: mdURL, encoding: .utf8)
        #expect(markdown.contains("*["))
        let ruleMarkdown = try String(contentsOf: ruleMdURL, encoding: .utf8)
        #expect(!ruleMarkdown.contains("*["))
    }

    @Test("a finished job remembers where its sidecars landed, a numbered copy included")
    func batchJobRemembersItsSidecars() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = [ExportPreset.builtIn(for: .srt)!.id]
        model.autoExportRules = []
        let source = scratch.appendingPathComponent("talk.mp4")
        try Data("fake".utf8).write(to: source)
        try Data("downloaded".utf8).write(to: scratch.appendingPathComponent("talk.srt"))
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let numbered = scratch.appendingPathComponent("talk (2).srt")
        #expect(await Self.waitForFile(at: numbered))
        let deadline = ContinuousClock.now + .seconds(30)
        while model.batchExports[job.id] == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.batchExports[job.id] == BatchJobExports(written: [numbered]))
        #expect(try String(contentsOf: scratch.appendingPathComponent("talk.srt"), encoding: .utf8) == "downloaded")
    }

    @Test("a job whose folder refuses its files records which formats failed, and Retry or Clear Finished forget it")
    func batchJobRemembersFailedSidecars() async throws {
        let scratch = try Self.makeScratchDirectory()
        let source = scratch.appendingPathComponent("talk.mp4")
        try Data("fake".utf8).write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scratch.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.path)
            try? FileManager.default.removeItem(at: scratch)
        }
        let model = makeModel()
        model.batchExportPresetIDs = [ExportPreset.builtIn(for: .srt)!.id]
        model.autoExportRules = []
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let deadline = ContinuousClock.now + .seconds(30)
        while model.batchExports[job.id] == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let exports = try #require(model.batchExports[job.id])
        #expect(exports.written.isEmpty)
        #expect(exports.failedExtensions == ["srt"])
        #expect(exports.failure?.isEmpty == false)

        model.batchJobs = [BatchJob(id: job.id, url: source, status: .failed)]
        model.retryBatchJobs([job.id])
        model.batchTask?.cancel()
        model.batchTask = nil
        #expect(model.batchExports[job.id] == nil)

        model.batchExports[job.id] = exports
        model.batchJobs = [BatchJob(id: job.id, url: source, status: .done)]
        model.clearFinishedBatchJobs()
        #expect(model.batchExports.isEmpty)
    }

    private static func waitForEntries(in model: AppModel, timeout: TimeInterval = 30) async -> [LibraryEntry] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let entries = await model.library.list()
            if !entries.isEmpty { return entries }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await model.library.list()
    }

    @Test("a completed batch job persists to the library titled from its source file")
    func completedBatchJobPersistsToLibrary() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.selectedEntryID = "keep-me"
        let source = scratch.appendingPathComponent("interview.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let entries = await Self.waitForEntries(in: model)
        #expect(entries.count == 1)
        #expect(entries.first?.title == "interview")
        let loaded = try await model.library.load(try #require(entries.first?.id))
        #expect(loaded.document.audioURL != nil)
        #expect(model.selectedEntryID == "keep-me")
        let landed = await Self.waitForEntryID(of: job.id, in: model)
        #expect(landed == entries.first?.id)
        #expect(model.batchJobs.first?.transcript == nil)
        #expect(model.batchJobs.first?.segmentCount == 1)
    }

    @Test("a summary asked for on an unsaved batch job follows it into its entry")
    func summaryOnUnsavedBatchJobLandsInTheEntry() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.autoExportRules = []
        model.cardMetadataOperation = { _ in nil }
        let source = scratch.appendingPathComponent("standup.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]
        let (release, releaser) = AsyncStream<Void>.makeStream()
        model.summariseOperation = { _, _ in
            for await _ in release { break }
            return Summary(text: "batch summary")
        }

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        model.openBatchJobTranscript(job.id)
        #expect(model.selectedEntryID == nil)
        model.summariseTranscript()
        #expect(model.isSummarising)

        let entryID = try #require(await Self.waitForEntryID(of: job.id, in: model))
        #expect(model.selectedEntryID == entryID)
        #expect(model.isSummarising)
        releaser.finish()

        let summarised = await Self.waitUntil { !model.isSummarising && model.transcript?.summary != nil }
        #expect(summarised)
        #expect(model.transcript?.summary?.text == "batch summary")
        #expect(try await model.library.load(entryID).document.transcript.summary?.text == "batch summary")
    }

    private static func waitForEntryID(
        of jobID: BatchJob.ID, in model: AppModel, timeout: TimeInterval = 30
    ) async -> LibraryEntry.ID? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let id = model.batchJobs.first(where: { $0.id == jobID })?.entryID { return id }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private static func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("an edit to a finished batch job reaches its library entry")
    func batchJobEditReachesEntry() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        let source = scratch.appendingPathComponent("memo.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]
        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        let entryID = try #require(await Self.waitForEntryID(of: job.id, in: model))
        model.route = .batch

        model.openBatchJobTranscript(job.id)
        let landed = await Self.waitUntil { model.selectedEntryID == entryID && model.transcript != nil }
        #expect(landed)
        model.editSegment(id: 0, newText: "corrected")
        await model.flushPendingTranscriptSave()

        let stored = try await model.library.load(entryID)
        #expect(stored.document.transcript.segments.first?.text == "corrected")
        #expect(model.phase == .ready)
        #expect(model.route == .transcript)
    }

    @Test("an entry still loading for the last job opened doesn't land over the next one")
    func pendingOpenYieldsToTheNextOpen() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.settings.generatesCardMetadata = false
        let source = scratch.appendingPathComponent("saved.wav")
        try Data("fake".utf8).write(to: source)
        let saved = BatchJob(url: source, status: .transcribing)
        let unsaved = BatchJob(url: Self.makeURL("unsaved"), status: .done, transcript: Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "the unsaved job")],
            language: "en",
            modelName: "stub"
        ))
        model.batchJobs = [saved, unsaved]
        await model.handleBatchEvent(.completed(jobID: saved.id, transcript: Self.makeTranscript()))
        _ = try #require(await Self.waitForEntryID(of: saved.id, in: model))
        model.selectedBatchJobID = nil
        model.transcript = nil

        let opening = try #require(model.openBatchJobTranscript(saved.id))
        model.openBatchJobTranscript(unsaved.id)

        await #expect(throws: CancellationError.self) { _ = try await opening.value }
        #expect(model.selectedBatchJobID == unsaved.id)
        #expect(model.selectedEntryID == nil)
        #expect(model.transcript?.segments.first?.text == "the unsaved job")
    }

    @Test("the bridge's selectBatchJob returns once the job's entry is on screen")
    func bridgeSelectWaitsForTheEntry() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.settings.generatesCardMetadata = false
        let source = scratch.appendingPathComponent("bridge.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        let other = BatchJob(url: Self.makeURL("other"), status: .done, transcript: Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "the other job")],
            language: "en",
            modelName: "stub"
        ))
        model.batchJobs = [job, other]
        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        let entryID = try #require(await Self.waitForEntryID(of: job.id, in: model))
        model.openBatchJobTranscript(other.id)
        #expect(model.transcript?.segments.first?.text == "the other job")
        model.openQueue()
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let command = try #require(server.batchCommands().first { $0.name == "selectBatchJob" })

        _ = try await command.handler(
            try command.validate(AutomationArgs(["id": .string(job.id.uuidString)])), context
        )

        #expect(model.selectedEntryID == entryID)
        #expect(model.transcript?.segments.first?.text == "hi")
        #expect(model.route == .transcript)
    }

    @Test("an edit made while the opened job's add is in flight lands in the entry it becomes")
    func batchJobEditBeforeTheEntryLands() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        let source = scratch.appendingPathComponent("early.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        model.openBatchJobTranscript(job.id)
        #expect(model.selectedEntryID == nil)
        model.editSegment(id: 0, newText: "fixed early")

        let entryID = try #require(await Self.waitForEntryID(of: job.id, in: model))
        #expect(model.selectedEntryID == entryID)
        #expect(model.transcript?.segments.first?.text == "fixed early")
        await model.flushPendingTranscriptSave()
        let stored = try await model.library.load(entryID)
        #expect(stored.document.transcript.segments.first?.text == "fixed early")
    }

    @Test("an edit to a job left before its add returns is saved to the entry anyway")
    func batchJobEditLeftBehind() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        let source = scratch.appendingPathComponent("left.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        let other = BatchJob(url: Self.makeURL("other"), status: .done, transcript: Self.makeTranscript())
        model.batchJobs = [job, other]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        model.openBatchJobTranscript(job.id)
        model.editSegment(id: 0, newText: "kept")
        model.openBatchJobTranscript(other.id)

        let entryID = try #require(await Self.waitForEntryID(of: job.id, in: model))
        #expect(model.selectedEntryID == nil)
        var storedText: String?
        for _ in 0..<3_000 {
            storedText = try await model.library.load(entryID).document.transcript.segments.first?.text
            if storedText == "kept" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(storedText == "kept")
    }

    @Test("the wave's one refresh waits for the last job's add, sent back to back with the finish")
    func libraryRefreshesAtWaveFinish() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        await model.libraryRefreshTask?.value
        model.batchExportPresetIDs = []
        model.settings.generatesCardMetadata = false
        let source = scratch.appendingPathComponent("clip.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]
        let refreshesBefore = model.libraryRefreshes

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))
        await model.handleBatchEvent(.finished)
        await model.batchClosingRefresh?.value
        await model.libraryRefreshTask?.value

        #expect(model.libraryEntries.count == 1)
        #expect(model.libraryRefreshes == refreshesBefore + 1)
    }

    @Test("cancelling the running job with nothing behind it still refreshes the list for the finished ones")
    func cancellingTheLastJobRefreshesAfterItsAdds() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        await model.libraryRefreshTask?.value
        model.batchExportPresetIDs = []
        model.settings.generatesCardMetadata = false
        let source = scratch.appendingPathComponent("finished.wav")
        try Data("fake".utf8).write(to: source)
        let done = BatchJob(url: source, status: .transcribing)
        let running = Self.makeJob("running")
        model.batchJobs = [done, running]

        await model.handleBatchEvent(.completed(jobID: done.id, transcript: Self.makeTranscript()))
        await model.handleBatchEvent(.started(jobID: running.id))
        model.cancelBatchJob(running.id)
        await model.batchClosingRefresh?.value
        await model.libraryRefreshTask?.value

        #expect(model.libraryEntries.count == 1)
        #expect(model.batchJobs.map(\.status) == [.done, .cancelled])
    }

    @Test("a cancelled run still refreshes the list once the adds it finished land")
    func cancelledRunRefreshesAfterItsAdds() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        await model.libraryRefreshTask?.value
        model.batchExportPresetIDs = []
        model.settings.generatesCardMetadata = false
        let source = scratch.appendingPathComponent("first.wav")
        try Data("fake".utf8).write(to: source)
        let done = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [done, Self.makeJob("second")]

        await model.handleBatchEvent(.completed(jobID: done.id, transcript: Self.makeTranscript()))
        model.cancelAllInFlightBatchJobs()
        await model.batchClosingRefresh?.value
        await model.libraryRefreshTask?.value

        #expect(model.libraryEntries.count == 1)
    }

    @Test("a batch job's add takes the digest the import already hashed")
    func batchAddReusesTheImportDigest() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        let source = scratch.appendingPathComponent("hashed.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing, sourceDigest: "digest-from-the-import")
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let entries = await Self.waitForEntries(in: model)
        #expect(entries.first?.manifest.sourceDigest == "digest-from-the-import")
    }

    @Test("a retried job hashes the file as it is now, not as the import found it")
    func retryDropsTheImportDigest() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        let source = scratch.appendingPathComponent("rewritten.wav")
        try Data("first take".utf8).write(to: source)
        let stale = try #require(try SourceDigest.compute(contentsOf: source))
        let job = BatchJob(url: source, status: .failed, error: "boom", sourceDigest: stale)
        model.batchJobs = [job]
        try Data("second take".utf8).write(to: source)

        model.retryBatchJob(job.id)
        model.batchTask?.cancel()
        model.batchTask = nil
        #expect(model.batchJobs[0].sourceDigest == nil)
        await model.handleBatchEvent(.started(jobID: job.id))
        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let entries = await Self.waitForEntries(in: model)
        let stored = try #require(entries.first?.manifest.sourceDigest)
        #expect(stored != stale)
        #expect(stored == (try SourceDigest.compute(contentsOf: source)))
    }

    @Test("persisting a batch job does not re-run its auto-export rules")
    func batchPersistDoesNotRerunAutoExports() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        model.batchExportPresetIDs = []
        model.autoExportRules = [AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id])]
        let source = scratch.appendingPathComponent("clip.wav")
        try Data("fake".utf8).write(to: source)
        let job = BatchJob(url: source, status: .transcribing)
        model.batchJobs = [job]

        await model.handleBatchEvent(.completed(jobID: job.id, transcript: Self.makeTranscript()))

        let txt = scratch.appendingPathComponent("clip.txt")
        #expect(await Self.waitForFile(at: txt))
        _ = await Self.waitForEntries(in: model)
        try FileManager.default.removeItem(at: txt)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: txt.path))
    }

    @Test("pending, failed, in-flight and not yet saved jobs survive relaunch as pending")
    func batchQueueSurvivesRelaunch() {
        let libURL = makeTempLibraryURL("batch-queue")
        let model = AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: libURL)
        let pending = Self.makeJob("a")
        let failed = Self.makeJob("b", status: .failed)
        let running = Self.makeJob("c", status: .transcribing)
        let done = Self.makeJob("d", status: .done)
        let unsaved = BatchJob(url: Self.makeURL("e"), status: .done, transcript: Self.makeTranscript())
        model.batchJobs = [pending, failed, running, done, unsaved]

        let restored = AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: libURL)

        #expect(restored.batchJobs.map(\.url) == [pending.url, failed.url, running.url, unsaved.url])
        #expect(restored.batchJobs.allSatisfy { $0.status == .pending })
        #expect(restored.batchTask == nil)
        #expect(restored.route == .transcript, "Parola opens on the Library page; the queue waits under Activity")
        #expect(restored.isBrowsingWholeLibrary)
        #expect(restored.sidebarShowsActivity)
        #expect(restored.canResumeBatch)
    }

    @Test("what waits behind a recording survives relaunch: a file in the queue, links in line")
    func waitingArrivalsSurviveRelaunch() {
        let libURL = makeTempLibraryURL("waiting-arrivals")
        let model = AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: libURL)
        let file = Self.makeURL("waiting")
        let link = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        model.installTestTake(source: .microphone)
        model.transcribe(fileURL: file)
        model.transcribeYouTube(urlString: link)
        model.fetchYouTubeSubs(urlString: link)

        let restored = AppModel(skipBootstrap: true, defaults: makeIsolatedDefaults(), libraryURL: libURL)

        #expect(restored.batchJobs.map(\.url) == [file])
        #expect(restored.heldBatchJobIDs == Set(restored.batchJobs.map(\.id)))
        #expect(restored.deferredLinks == [.transcribe(link), .subtitles(link)])
        restored.cancelCurrentWork()
    }

    @Test("a batch job that starts or finishes over a failure posts the failure as a notice before taking the phase")
    func batchPhaseWritesKeepTheFailure() async {
        let model = makeModel()
        let first = Self.makeJob("first")
        let second = Self.makeJob("second")
        model.batchJobs = [first, second]
        model.phase = .failed(message: "Couldn't open Voice memo 3")

        await model.handleBatchEvent(.started(jobID: first.id))
        #expect(model.exportNotice?.message == "Couldn't open Voice memo 3")
        #expect(model.exportNotice?.tone == .failure)
        #expect(model.batchOwnsPhase)

        model.exportNotice = nil
        await model.handleBatchEvent(.started(jobID: second.id))
        #expect(model.exportNotice == nil, "the batch's own phase was showing, not a failure")

        model.phase = .failed(message: "Couldn't open Voice memo 4")
        await model.handleBatchEvent(.finished)
        #expect(model.exportNotice?.message == "Couldn't open Voice memo 4")
        #expect(model.phase == .ready)
    }

    @Test("opening a job's unsaved transcript from the queue posts a failure the queue never showed")
    func openingAJobKeepsTheFailure() {
        let model = makeModel()
        let done = BatchJob(url: Self.makeURL("done"), status: .done, transcript: Self.makeTranscript())
        model.batchJobs = [done]
        model.openQueue()
        model.phase = .failed(message: "Couldn't open Voice memo 3")

        model.openBatchJobTranscript(done.id)

        #expect(model.exportNotice?.message == "Couldn't open Voice memo 3")
        #expect(model.phase == .ready)
        #expect(model.route == .transcript)
    }

    @Test("the queue file is deleted when the batch clears or finishes")
    func batchQueueFileDeletedOnClear() {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a")]
        #expect(FileManager.default.fileExists(atPath: model.batchQueueFileURL.path))
        model.clearBatch()
        #expect(!FileManager.default.fileExists(atPath: model.batchQueueFileURL.path))

        model.batchJobs = [Self.makeJob("b")]
        #expect(FileManager.default.fileExists(atPath: model.batchQueueFileURL.path))
        model.batchJobs[0].status = .done
        #expect(!FileManager.default.fileExists(atPath: model.batchQueueFileURL.path))
    }

    @Test("resumePendingBatchJobs starts the queue only when idle with pending jobs")
    func resumeStartsIdlePendingQueue() {
        let model = makeModel()
        #expect(model.canResumeBatch == false)

        model.batchJobs = [Self.makeJob("a"), Self.makeJob("run", status: .transcribing)]
        #expect(model.canResumeBatch == false)

        model.batchJobs[1].status = .done
        #expect(model.canResumeBatch)

        model.resumePendingBatchJobs()
        #expect(model.batchTask != nil)
        model.batchTask?.cancel()
        model.batchTask = nil
    }

    @Test("a model that won't download holds the queue for Resume and says so once, instead of failing every file")
    func modelFailureHoldsTheQueue() async {
        let model = makeModel()
        let jobs = [Self.makeJob("a"), Self.makeJob("b"), Self.makeJob("c")]
        model.batchJobs = jobs
        model.batchTask = Task {}
        model.noteBatchModelDownload("openai_whisper-tiny", fraction: 0.4)
        #expect(model.batchModelDownload?.fraction == 0.4)

        await model.handleBatchEvent(.started(jobID: jobs[0].id))
        await model.handleBatchEvent(.stage(jobID: jobs[0].id, stage: .checkingLanguages))
        await model.handleBatchEvent(.progress(jobID: jobs[0].id, fraction: 0.3))
        let offline = ParolaError.modelDownloadFailed("openai_whisper-tiny", underlying: "The Internet connection appears to be offline.")
        await model.handleBatchEvent(.failed(jobID: jobs[0].id, reason: "offline", error: offline))

        #expect(model.batchJobs.allSatisfy { $0.status == .pending })
        #expect(model.batchProgress.stage(for: jobs[0].id) == nil, "a held job starts its run over when it resumes")
        #expect(model.batchProgress.fraction(for: jobs[0].id) == 0)
        #expect(model.batchTask == nil)
        #expect(model.canResumeBatch)
        #expect(model.batchModelDownload == nil)
        #expect(model.exportNotice?.tone == .failure)
    }

    @Test("cancelCurrentWork marks all in-flight batch jobs cancelled and returns phase to idle")
    func cancelCurrentWorkMarksBatchJobsCancelled() async {
        let model = makeModel()
        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/a.wav"), URL(fileURLWithPath: "/tmp/b.wav")])
        await model.handleBatchEvent(.started(jobID: model.batchJobs[0].id))
        model.cancelCurrentWork()
        #expect(model.batchJobs.allSatisfy { $0.status == .cancelled })
        #expect(model.phase == .idle)
    }

    @Test("cancelCurrentWork with a loaded transcript and nothing in flight leaves phase .ready")
    func cancelCurrentWorkWithReadyPhaseAndNoWorkKeepsReady() {
        let model = makeModel()
        model.transcript = Self.makeTranscript()
        model.phase = .ready

        model.cancelCurrentWork()

        #expect(model.phase == .ready)
    }

    @Test("a batch job whose entry hasn't landed opens its own copy without a library selection")
    func openingAnUnsavedJobClearsSelectedEntry() async {
        let model = makeModel()
        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/a.wav")])
        let jobID = model.batchJobs[0].id
        await model.handleBatchEvent(.started(jobID: jobID))
        let t = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "t")], language: "en", modelName: "m")
        await model.handleBatchEvent(.completed(jobID: jobID, transcript: t))

        model.selectedEntryID = "stale-entry"
        model.openBatchJobTranscript(jobID)
        #expect(model.selectedEntryID == nil)
    }

    private static func installStaleArtifacts(on model: AppModel) {
        model.promptOutput = AppModel.PromptOutput(promptName: "p", text: "stale")
        model.actionItems = [ActionItem(task: "stale task")]
        model.smartChapters = [Chapter(title: "stale chapter", start: 0)]
    }

    private static func expectArtifactsCleared(on model: AppModel) {
        #expect(model.promptOutput == nil)
        #expect(model.actionItems.isEmpty)
        #expect(model.smartChapters.isEmpty)
    }

    @Test("opening a batch job clears artifacts derived from the previous transcript")
    func openingAJobClearsDerivedArtifacts() async {
        let model = makeModel()
        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/a.wav")])
        let jobID = model.batchJobs[0].id
        await model.handleBatchEvent(.started(jobID: jobID))
        await model.handleBatchEvent(.completed(jobID: jobID, transcript: Self.makeTranscript()))

        Self.installStaleArtifacts(on: model)
        model.openBatchJobTranscript(jobID)
        Self.expectArtifactsCleared(on: model)
    }

    @Test("a finished streaming recording persists its captured audio for playback")
    func streamingFinishPersistsCapturedAudio() async throws {
        let scratch = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = makeModel()
        let wav = scratch.appendingPathComponent("capture.wav")
        try Data("fake".utf8).write(to: wav)
        let final = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "t")],
            language: "en",
            modelName: "m",
            sourceURL: wav
        )

        await model.handleStreamingEvent(.finished(final))

        #expect(model.sourceFileURL == wav)
        let entries = await Self.waitForEntries(in: model)
        #expect(entries.count == 1)
        let loaded = try await model.library.load(try #require(entries.first?.id))
        #expect(loaded.document.audioURL != nil)
    }

    @Test("a finished recording clears artifacts derived from the previous transcript")
    func streamingFinishClearsDerivedArtifacts() async {
        let model = makeModel()
        Self.installStaleArtifacts(on: model)

        await model.handleStreamingEvent(.finished(Self.makeTranscript()))

        Self.expectArtifactsCleared(on: model)
    }

    @Test("progress events move the running job's bar and never walk it backwards")
    func batchProgressUpdatesJob() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing), Self.makeJob("b")]
        let id = model.batchJobs[0].id

        await model.handleBatchEvent(.progress(jobID: id, fraction: 0.4))
        #expect(model.batchProgress.fraction(for: id) == 0.4)

        await model.handleBatchEvent(.progress(jobID: id, fraction: 0.15))
        #expect(model.batchProgress.fraction(for: id) == 0.4)

        #expect(model.batchProgress.fraction(for: model.batchJobs[1].id) == 0)
    }

    @Test("a job checking its file for other languages says so and counts its own bar up from zero")
    func languageCheckRestartsTheJobsBar() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing)]
        let id = model.batchJobs[0].id

        await model.handleBatchEvent(.progress(jobID: id, fraction: 1))
        await model.handleBatchEvent(.stage(jobID: id, stage: .checkingLanguages))
        #expect(model.batchProgress.fraction(for: id) == 0)
        #expect(model.batchProgress.box(for: id).check == .languages)

        await model.handleBatchEvent(.progress(jobID: id, fraction: 0.42))
        let box = model.batchProgress.box(for: id)
        let line = BatchJobStatus.text(
            status: .transcribing, progress: box.fraction, error: nil, segmentCount: 0, check: box.check
        )
        #expect(line.hasPrefix("Checking for other languages · ") && line.contains("42"))
        #expect(BatchJobStatus.text(status: .transcribing, progress: 0, error: nil, segmentCount: 0, check: .languages)
            == "Checking for other languages…")
    }

    @Test("the bridge's batch jobs carry the running job's stage, named as the file and take stages are")
    func bridgeJobsCarryTheStage() async throws {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing), Self.makeJob("b", status: .done)]
        let running = model.batchJobs[0].id
        await model.handleBatchEvent(.stage(jobID: model.batchJobs[1].id, stage: .detectingSpeakers))
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let command = try #require(server.batchCommands().first { $0.name == "getBatchJobs" })
        func stages() async throws -> [AutomationValue?] {
            guard case .array(let jobs) = try await command.handler(AutomationArgs([:]), context) else { return [] }
            return jobs.map { job in
                guard case .object(let fields) = job else { return nil }
                return fields["stage"]
            }
        }

        #expect(try await stages() == [.null, .null])
        await model.handleBatchEvent(.stage(jobID: running, stage: .transcribing))
        #expect(try await stages() == [.string("transcribing"), .null])
        await model.handleBatchEvent(.progress(jobID: running, fraction: 1))
        await model.handleBatchEvent(.stage(jobID: running, stage: .checkingLanguages))
        #expect(try await stages() == [.string("checkingLanguages"), .null])
        #expect(model.batchProgress.fraction(for: running) == 0)
    }

    @Test("a job decoding its closing lines again says so, and the language check after it starts from zero again")
    func signOffCheckRestartsTheJobsBar() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing)]
        let id = model.batchJobs[0].id

        await model.handleBatchEvent(.progress(jobID: id, fraction: 1))
        await model.handleBatchEvent(.stage(jobID: id, stage: .checkingSignOffs))
        #expect(model.batchProgress.fraction(for: id) == 0)
        #expect(model.batchProgress.box(for: id).check == .signOffs)

        await model.handleBatchEvent(.progress(jobID: id, fraction: 0.5))
        #expect(BatchJobStatus.text(status: .transcribing, progress: 0.5, error: nil, segmentCount: 0, check: .signOffs)
            .hasPrefix("Checking the endings · "))
        #expect(BatchJobStatus.text(status: .transcribing, progress: 0, error: nil, segmentCount: 0, check: .signOffs)
            == "Checking the endings…")

        await model.handleBatchEvent(.stage(jobID: id, stage: .checkingLanguages))
        #expect(model.batchProgress.fraction(for: id) == 0)
        #expect(model.batchProgress.box(for: id).check == .languages)
    }

    @Test("a progress tick leaves the job list and every other row's bar alone")
    func batchProgressTouchesOnlyItsOwnBar() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing), Self.makeJob("b")]
        let running = model.batchJobs[0].id
        let waiting = model.batchJobs[1].id
        let listOrOtherBar = BatchObservationFlag()
        withObservationTracking {
            _ = model.batchJobs
            _ = model.batchBuckets
            _ = model.batchProgress.box(for: waiting).fraction
        } onChange: {
            listOrOtherBar.fired = true
        }
        let ownBar = BatchObservationFlag()
        withObservationTracking {
            _ = model.batchProgress.box(for: running).fraction
        } onChange: {
            ownBar.fired = true
        }

        await model.handleBatchEvent(.progress(jobID: running, fraction: 0.3))

        #expect(!listOrOtherBar.fired)
        #expect(ownBar.fired)
        #expect(model.batchProgress.fraction(for: running) == 0.3)
    }

    @Test("a landing that changes nothing a row shows leaves the queue page's inputs alone")
    func batchLandingLeavesRowsAlone() {
        let model = makeModel()
        var done = Self.makeJob("a", status: .done)
        done.transcript = Self.makeTranscript()
        done.segmentCount = 1
        model.batchJobs = [done, Self.makeJob("b")]
        let moved = BatchObservationFlag()
        withObservationTracking {
            _ = model.batchBuckets
        } onChange: {
            moved.fired = true
        }

        model.landBatchJobEntry("entry-a", jobID: done.id)

        #expect(model.batchJobs[0].entryID == "entry-a")
        #expect(model.batchJobs[0].transcript == nil)
        #expect(!moved.fired)
    }

    @Test("a landing after the run ended leaves Resume and the rows alone")
    func batchLateLandingLeavesResumeAlone() {
        let model = makeModel()
        var done = Self.makeJob("a", status: .done)
        done.transcript = Self.makeTranscript()
        done.segmentCount = 1
        model.batchJobs = [done, Self.makeJob("b")]
        let moved = BatchObservationFlag()
        withObservationTracking {
            _ = model.canResumeBatch
            _ = model.batchBuckets
        } onChange: {
            moved.fired = true
        }

        model.landBatchJobEntry("entry-a", jobID: done.id)

        #expect(!moved.fired)
    }

    @Test("a status change reaches the queue page's inputs")
    func batchStatusChangeReachesRows() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .transcribing)]
        let moved = BatchObservationFlag()
        withObservationTracking {
            _ = model.batchBuckets
        } onChange: {
            moved.fired = true
        }

        await model.handleBatchEvent(.failed(jobID: model.batchJobs[0].id, reason: "no"))

        #expect(moved.fired)
        #expect(model.batchBuckets.rows(.failed).first?.error == "no")
    }

    @Test("progress for a cancelled job is ignored")
    func batchProgressSkipsCancelledJob() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("a", status: .cancelled)]

        await model.handleBatchEvent(.progress(jobID: model.batchJobs[0].id, fraction: 0.9))

        #expect(model.batchProgress.fraction(for: model.batchJobs[0].id) == 0)
    }

    @Test("arrivals during recording defer instead of stomping capture")
    func recordingDefersArrivals() {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let url = URL(fileURLWithPath: "/tmp/arrival.wav")
        model.transcribe(fileURL: url)
        #expect(model.deferredArrivals == [url])
        #expect(model.recording?.isCapturing == true)
        #expect(model.route == .recording)
        #expect(model.batchJobs.isEmpty)

        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/b.wav")])
        #expect(model.deferredArrivals.count == 2)
        #expect(model.batchJobs.isEmpty)
    }

    @Test("a link pasted again while a take records waits once, and the take answers each time")
    func recordingDefersARepeatedLinkOnce() {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let link = "https://youtu.be/dQw4w9WgXcQ"

        #expect(model.transcribeYouTube(urlString: link) == .parked)
        let first = model.exportNotice?.id
        model.dismissExportNotice()
        #expect(model.transcribeYouTube(urlString: link) == .parked)
        #expect(model.fetchYouTubeSubs(urlString: link) == .parked)

        #expect(model.deferredLinks == [.transcribe(link), .subtitles(link)])
        #expect(model.exportNotice?.message == "Finish the recording first.")
        #expect(model.exportNotice?.id != first, "the repeat got no answer of its own")
    }

    @Test("a file handed over again while a take records waits once, and the take answers each time")
    func recordingDefersARepeatOnce() {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let url = URL(fileURLWithPath: "/tmp/arrival.wav")
        let other = URL(fileURLWithPath: "/tmp/other.wav")

        model.transcribe(fileURL: url)
        let first = model.exportNotice?.id
        model.dismissExportNotice()
        model.transcribe(fileURL: url)
        model.startBatch(urls: [other, URL(fileURLWithPath: "/tmp/../tmp/arrival.wav")])

        #expect(model.deferredArrivals == [url, other])
        #expect(model.exportNotice?.message == "Finish the recording first.")
        #expect(model.exportNotice?.id != first, "the repeat got no answer of its own")
    }

    @Test("watched-folder arrivals wait in their own lane while a file transcription is running")
    func watchedArrivalWaitsDuringFileTranscription() async {
        let model = makeModel()
        model.fileTranscribeTask = Task {}
        let url = URL(fileURLWithPath: "/tmp/watched.wav")

        model.handleWatchedArrival(url)

        #expect(model.watchedArrivals.map(\.url) == [url])
        #expect(model.watchedLaneTask == nil)
        #expect(model.deferredArrivals.isEmpty)
        model.watchedArrivals = []
        model.fileTranscribeTask?.cancel()
        model.fileTranscribeTask = nil
    }

    @Test("startBatch defers while a single-file transcription is running")
    func startBatchDefersDuringFileTranscription() {
        let model = makeModel()
        let running = AppModel.Phase.transcribing(file: URL(fileURLWithPath: "/tmp/single.wav"))
        model.phase = running
        model.fileTranscribeTask = Task {}
        let url = URL(fileURLWithPath: "/tmp/queued.wav")

        model.startBatch(urls: [url])

        #expect(model.deferredArrivals == [url])
        #expect(model.batchJobs.isEmpty)
        #expect(model.batchTask == nil)
        #expect(model.phase == running)
        model.fileTranscribeTask?.cancel()
        model.fileTranscribeTask = nil
    }

    @Test("a batch deferred behind a single-file run starts when that run drains")
    func deferredBatchStartsAfterFileTranscription() async {
        let model = makeModel()
        model.fileTranscribeTask = Task {}
        let url = Self.makeFile("queued.wav")
        model.startBatch(urls: [url])
        #expect(model.batchJobs.isEmpty)

        model.fileTranscribeTask?.cancel()
        model.fileTranscribeTask = nil
        model.transcript = Self.makeTranscript()
        model.phase = .ready
        model.drainDeferredArrivals()
        await model.awaitBatchImport()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.map(\.url) == [url])
        model.clearBatch()
    }

    @Test("addBatchFiles defers onto a finished queue while a single-file run is in flight")
    func addBatchFilesDefersDuringFileTranscription() async {
        let model = makeModel()
        model.batchJobs = [Self.makeJob("finished", status: .done)]
        model.fileTranscribeTask = Task {}
        let url = Self.makeFile("late.wav")

        model.addBatchFiles([url])

        #expect(model.deferredArrivals == [url])
        #expect(model.batchJobs.map(\.url) == [Self.makeURL("finished")])
        #expect(model.batchTask == nil)

        model.fileTranscribeTask?.cancel()
        model.fileTranscribeTask = nil
        model.phase = .ready
        model.drainDeferredArrivals()
        await model.awaitBatchImport()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == url })
        model.clearBatch()
    }

    @Test("startBatch appends to a queue restored from a quit instead of discarding it")
    func startBatchKeepsRestoredPendingJobs() throws {
        let model = makeModel()
        let restored = [Self.makeURL("restored-a"), Self.makeURL("restored-b")]
        try FileManager.default.createDirectory(
            at: model.batchQueueFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(restored).write(to: model.batchQueueFileURL)

        model.restoreBatchQueue()
        #expect(model.batchJobs.map(\.url) == restored)
        let selected = try #require(model.selectedBatchJobID)

        let added = Self.makeURL("added")
        model.startBatch(urls: [added])

        #expect(model.batchJobs.map(\.url) == restored + [added])
        #expect(model.batchJobs.allSatisfy { $0.status == .pending })
        #expect(model.selectedBatchJobID == selected)

        let snapshot = try JSONDecoder().decode([SavedQueueJob].self, from: Data(contentsOf: model.batchQueueFileURL))
        #expect(snapshot.map(\.url) == restored + [added])
        model.clearBatch()
    }

    @Test("startBatch during a running batch appends instead of stranding the in-flight job")
    func startBatchDuringRunningBatchAppends() async {
        let model = makeModel()
        model.startBatch(urls: [Self.makeURL("a")])
        let jobID = model.batchJobs[0].id
        await model.handleBatchEvent(.started(jobID: jobID))
        let live = model.batchTask

        model.startBatch(urls: [Self.makeURL("b")])

        #expect(model.batchJobs.map(\.url) == [Self.makeURL("a"), Self.makeURL("b")])
        #expect(model.batchJobs[0].status == .transcribing)
        #expect(model.batchJobs[1].status == .pending)
        #expect(model.selectedBatchJobID == jobID)
        #expect(model.batchTask == live)
        model.clearBatch()
    }

    @Test("a finished batch drains the files parked while it ran")
    func finishedBatchDrainsDeferredArrivals() async {
        let model = makeModel()
        model.startBatch(urls: [Self.makeURL("a")])
        let jobID = model.batchJobs[0].id
        await model.handleBatchEvent(.started(jobID: jobID))
        let parked = Self.makeFile("parked.wav")
        model.deferredArrivals = [parked]

        await model.handleBatchEvent(.completed(jobID: jobID, transcript: Self.makeTranscript()))
        await model.handleBatchEvent(.finished)
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == parked })
        model.clearBatch()
    }

    @Test("a batch that ends on a failure and a cancellation still drains parked files")
    func finishedBatchDrainsAfterTerminalJobStates() async {
        let model = makeModel()
        model.startBatch(urls: [Self.makeURL("a"), Self.makeURL("b")])
        let failed = model.batchJobs[0].id
        let cancelled = model.batchJobs[1].id
        let parked = Self.makeFile("parked.wav")
        model.deferredArrivals = [parked]

        await model.handleBatchEvent(.failed(jobID: failed, reason: "boom"))
        await model.handleBatchEvent(.cancelled(jobID: cancelled))
        await model.handleBatchEvent(.finished)
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == parked })
        model.clearBatch()
    }

    @Test("parked files wait while a finished wave still has pending jobs behind it")
    func deferredArrivalsWaitForPendingJobs() async {
        let model = makeModel()
        model.startBatch(urls: [Self.makeURL("a")])
        let jobID = model.batchJobs[0].id
        await model.handleBatchEvent(.started(jobID: jobID))
        model.batchJobs.append(Self.makeJob("queued"))
        let parked = Self.makeFile("parked.wav")
        model.deferredArrivals = [parked]

        await model.handleBatchEvent(.completed(jobID: jobID, transcript: Self.makeTranscript()))
        await model.handleBatchEvent(.finished)

        #expect(model.deferredArrivals == [parked])
        #expect(model.batchJobs.map(\.url).contains(parked) == false)

        model.batchJobs[1].status = .done
        await model.handleBatchEvent(.finished)
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == parked })
        model.clearBatch()
    }

    @Test("a parked project drains as a project whatever case its extension carries")
    func drainRecognisesUppercaseProjectExtension() {
        let model = makeModel()
        model.deferredArrivals = [URL(fileURLWithPath: "/tmp/AppModelBatchTests/Notes.Parola")]

        model.drainDeferredArrivals()

        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.isEmpty)
    }

    @Test("only a take defers arrivals, whatever the phase")
    func takeDeferralMatrix() {
        let model = makeModel()
        let passThrough: [AppModel.Phase] = [
            .idle, .ready, .failed(message: "x"),
            .loadingModel(name: "m"),
            .downloadingModel(name: "m", progress: 0),
            .transcribing(file: URL(fileURLWithPath: "/tmp/t.wav")),
        ]
        for phase in passThrough {
            model.phase = phase
            #expect(!model.takeIsRunning)
        }

        model.installTestTake(source: .microphone)
        for phase in passThrough {
            model.phase = phase
            #expect(model.takeIsRunning)
        }
    }

    @Test("deferred arrivals drain into the batch when recording finishes")
    func deferredArrivalsDrainOnFinish() async {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let url = Self.makeFile("arrival.wav")
        model.transcribe(fileURL: url)
        let final = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "t")], language: "en", modelName: "m")
        await model.handleStreamingEvent(.finished(final))
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()
        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == url })
    }

    @Test("Retry on a failed run, pressed during a take, waits for it as a file or link handed over then does, and the file runs once the take ends")
    func retryDuringATakeWaitsForIt() async {
        let model = makeModel()
        model.linkFetcher = ScriptedLinkFetcher(fixture: URL(fileURLWithPath: "/tmp/never.wav"), failure: LinkDownloadFailure(reason: .unreachable))
        model.installTestTake(source: .microphone)
        let url = Self.makeFile("retried.wav")
        let link = "https://youtu.be/dQw4w9WgXcQ"

        model.performNoticeAction(ExportNotice.Action(title: "Retry", handler: .retryRun(.file(url, translateOverride: nil))))
        model.performNoticeAction(ExportNotice.Action(title: "Retry", handler: .retryRun(.link(.transcribe(link)))))

        #expect(model.deferredArrivals == [url], "the file's Retry went with its notice")
        #expect(model.deferredLinks == [.transcribe(link)], "the link's Retry went with its notice")
        #expect(model.exportNotice?.message == "Finish the recording first.")
        #expect(model.route == .recording)
        let final = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "t")], language: "en", modelName: "m")
        await model.handleStreamingEvent(.finished(final))
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()
        #expect(model.batchJobs.contains { $0.url == url }, "the retried file never ran after the take")
    }

    @Test("cancelling discards deferred arrivals, but those waiting for a take that records wait on with it")
    func cancelDiscardsDeferredArrivals() {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let arrival = URL(fileURLWithPath: "/tmp/arrival.wav")
        model.transcribe(fileURL: arrival)
        model.cancelCurrentWork()
        #expect(model.deferredArrivals == [arrival], "Cancel leaves the take recording, and what waits for it")

        model.endTestTake()
        model.cancelCurrentWork()
        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.isEmpty)
    }

    @Test("Retry on a failed run, pressed while a batch runs, joins the batch rather than running beside it")
    func retryDuringABatchJoinsIt() async {
        let model = makeModel()
        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/a.wav")])
        await model.handleBatchEvent(.started(jobID: model.batchJobs[0].id))
        let page = model.route
        let url = URL(fileURLWithPath: "/tmp/retried.wav")

        model.performNoticeAction(ExportNotice.Action(title: "Retry", handler: .retryRun(.file(url, translateOverride: nil))))
        await model.awaitBatchImport()

        #expect(model.batchJobs.contains { $0.url == url && $0.status == .pending })
        #expect(model.fileTranscribeTask == nil, "the Retry ran beside the batch")
        #expect(model.route == page, "the Retry took the batch's page")
    }

    @Test("single-file arrivals during a running batch join the queue")
    func runningBatchAbsorbsSingleArrival() async {
        let model = makeModel()
        model.startBatch(urls: [URL(fileURLWithPath: "/tmp/a.wav")])
        await model.handleBatchEvent(.started(jobID: model.batchJobs[0].id))
        let url = URL(fileURLWithPath: "/tmp/late.wav")
        model.transcribe(fileURL: url)
        await model.awaitBatchImport()
        #expect(model.batchJobs.contains { $0.url == url && $0.status == .pending })
        #expect(model.deferredArrivals.isEmpty)
    }

    @Test(".parola drop during recording defers instead of opening")
    func parolaDropDuringRecordingDefers() {
        let model = makeModel()
        model.transcript = Transcript(segments: [], language: "en", modelName: "m")
        model.installTestTake(source: .microphone)
        let url = URL(fileURLWithPath: "/tmp/arrival.parola")
        model.transcribe(fileURL: url)
        #expect(model.deferredArrivals == [url])
        #expect(model.recording?.isCapturing == true)
        #expect(model.route == .recording)
        #expect(model.transcript?.segments.isEmpty == true)
    }

    @Test(".parola arrivals drain separately from audio arrivals")
    func parolaArrivalsDrainSeparately() async {
        let model = makeModel()
        model.installTestTake(source: .microphone)
        let audio = Self.makeFile("audio.wav")
        let parola = Self.makeFile("doc.parola")
        model.transcribe(fileURL: audio)
        model.transcribe(fileURL: parola)
        #expect(model.deferredArrivals == [audio, parola])
        let final = Transcript(segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "t")], language: "en", modelName: "m")
        await model.handleStreamingEvent(.finished(final))
        await model.awaitArrivalDrain()
        await model.awaitBatchImport()
        #expect(model.deferredArrivals.isEmpty)
        #expect(model.batchJobs.contains { $0.url == audio })
        #expect(!model.batchJobs.contains { $0.url == parola })
    }
}

/// Counts the completion sound without reaching for the real player.
@MainActor
final class PlayCounter {
    private(set) var plays = 0
    func bump() { plays += 1 }
}
