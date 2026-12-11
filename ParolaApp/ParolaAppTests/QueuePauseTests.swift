import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Queue pause", .serialized)
struct QueuePauseTests {

    private func makeModel(_ label: String, defaults: UserDefaults = temporaryDefaults(), library: URL? = nil) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: library ?? makeTempLibraryURL("queue-pause-\(label)"))
        model.batchExportPresetIDs = []
        return model
    }

    private static func job(_ name: String, _ status: BatchJob.Status = .pending) -> BatchJob {
        BatchJob(url: URL(fileURLWithPath: "/tmp/QueuePauseTests/\(name).wav"), status: status)
    }

    private static func makeFile(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QueuePauseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data("fake".utf8).write(to: url)
        return url
    }

    private static let transcript = Transcript(
        segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hi")], language: "en", modelName: "stub"
    )

    @Test("the running file finishes, nothing starts after it, and Resume Queue starts the rest")
    func pauseLetsTheRunningFileFinish() async throws {
        let model = makeModel("finish")
        model.settings.playSoundWhenFinished = true
        let counter = PlayCounter()
        model.completionSoundPlayer = { counter.bump() }
        let running = BatchJob(url: try Self.makeFile("running.wav"), status: .transcribing)
        let next = Self.job("next")
        model.batchJobs = [running, next]
        model.batchTask = Task {}

        model.pauseBatchQueue()

        #expect(model.batchQueuePaused)
        try #require(!model.batchJobIsNextToRun(next.id))
        await model.handleBatchEvent(.completed(jobID: running.id, transcript: Self.transcript))
        await model.handleBatchEvent(.finished)
        await model.awaitLandingSteps()
        #expect(model.batchJobs.map(\.status) == [.done, .pending])
        #expect(model.batchTask == nil)
        #expect(counter.plays == 0, "the run isn't over while files wait")

        model.resumeBatchQueue()

        #expect(!model.batchQueuePaused)
        #expect(model.batchJobIsNextToRun(next.id))
        #expect(model.batchTask != nil)
        model.batchTask?.cancel()
        model.batchTask = nil
    }

    @Test("new files join a paused queue and wait, and Retry puts a file back in line without starting it")
    func arrivalsJoinAPausedQueue() throws {
        let model = makeModel("arrivals")
        let failed = Self.job("failed", .failed)
        model.batchJobs = [failed]
        model.pauseBatchQueue()
        try #require(model.batchQueuePaused)

        model.addBatchFiles([URL(fileURLWithPath: "/tmp/QueuePauseTests/new.wav")])
        model.retryBatchJob(failed.id)

        #expect(model.batchJobs.map(\.displayName) == ["failed", "new"])
        #expect(model.batchJobs.map(\.status) == [.pending, .pending])
        #expect(model.batchTask == nil)
        model.batchTask?.cancel()
        model.batchTask = nil
    }

    @Test("a paused queue holds the watched folders' files too, and Resume Queue lets them go")
    func pauseHoldsTheWatchedLane() {
        let model = makeModel("lane")
        model.pauseBatchQueue()

        model.enqueueWatchedArrival(WatchedArrival(url: URL(fileURLWithPath: "/tmp/QueuePauseTests/Inbox/arrival.wav")))

        #expect(model.watchedArrivals.count == 1)
        #expect(model.watchedLaneTask == nil)
        model.resumeBatchQueue()
        #expect(model.watchedLaneTask != nil)
        model.preemptWatchedLane()
    }

    @Test("Pause Queue is not saved: the queue comes back after a relaunch as it did before")
    func relaunchStartsUnpaused() {
        let defaults = temporaryDefaults()
        let library = makeTempLibraryURL("queue-pause-relaunch")
        let first = makeModel("relaunch", defaults: defaults, library: library)
        first.batchJobs = [Self.job("a"), Self.job("b")]
        first.pauseBatchQueue()
        first.saveBatchQueueSnapshot()

        let second = makeModel("relaunch", defaults: defaults, library: library)
        second.restoreBatchQueue()

        #expect(second.batchJobs.map(\.displayName) == ["a", "b"])
        #expect(!second.batchQueuePaused)
        #expect(second.canResumeBatch)
    }

    @Test("the header's Pause pauses; the paused notice counts the waiting files and its Resume resumes")
    func headerPausesAndNoticeResumes() throws {
        let model = makeModel("notice")
        model.batchJobs = [Self.job("running", .transcribing), Self.job("a"), Self.job("b")]
        let chip = HostedWindow(QueuePauseButton().environment(model), width: 200, height: 60)
        defer { chip.close() }

        #expect(HostedAccessibility.press(endingWith: "Toolbar.Button.PauseQueue", in: chip.host))
        try #require(model.batchQueuePaused)

        let notices = HostedWindow(QueueNotices().environment(model), width: 600, height: 200)
        defer { notices.close() }
        let elements = HostedAccessibility.elements(in: notices.host)
        let paused = elements.first { $0.identifier?.hasSuffix("Batch.Text.Paused") == true }
        #expect(paused?.words.contains("Queue paused. 2 files wait until you resume.") == true, "\(paused?.words ?? [])")
        #expect(!elements.contains { $0.identifier?.hasSuffix("Batch.Text.Waiting") == true })

        #expect(HostedAccessibility.press(endingWith: "Batch.Button.ResumeQueue", in: notices.host))
        #expect(!model.batchQueuePaused)
    }

    @Test("the paused notice reads as the count of files waiting")
    func pausedCopy() {
        let english = Locale(identifier: "en_US")
        #expect(QueueCopy.paused(0, locale: english) == "Queue paused. New files wait until you resume.")
        #expect(QueueCopy.paused(1, locale: english) == "Queue paused. 1 file waits until you resume.")
        #expect(QueueCopy.paused(3, locale: english) == "Queue paused. 3 files wait until you resume.")
    }

    @Test("the sidebar's Queue row shows the pause while work waits")
    func sidebarRowShowsThePause() {
        #expect(LibrarySidebar.queueSymbol(for: .inProgress(count: 2), paused: true) == "pause.circle")
        #expect(LibrarySidebar.queueSymbol(for: .inProgress(count: 2), paused: false) == "hourglass")
        #expect(LibrarySidebar.queueSymbol(for: .failed(count: 1), paused: true) == "exclamationmark.triangle")
    }
}
